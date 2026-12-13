#!/usr/bin/env python3
"""Verify Desktop Actions on Windows x64, with opt-in owned desktop effects."""

import argparse
import json
import os
import subprocess
import sys
import tomllib
from pathlib import Path
from tempfile import mkdtemp

from sdk_tooling import artifacts, windows
from sdk_tooling import vm_environment as vm
from sdk_tooling.adapters import git, support_inputs
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.manifest import read_section
from sdk_tooling.windows_delivery import TARGET, accept_x64, locked_fetch_args
from sdk_tooling.workspaces import temporary_workspace

from distribution.sources import (
    DESKTOP_APPLICATIONS,
    WINDOW_MANAGEMENT,
    locked_package,
    locked_revision,
    snapshot,
    source_url,
    verify_snapshot,
)

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = Path("fixtures/acceptance/windows")
ACCEPTANCE_RECEIPT = "desktop-actions-windows.json"


def dependency_source(root, environment):
    if (manifest := vm.source_manifest(environment)) is None:
        metadata = json.loads(
            subprocess.check_output(
                [
                    "cargo",
                    "metadata",
                    "--locked",
                    "--offline",
                    "--format-version",
                    "1",
                    "--filter-platform",
                    TARGET,
                ],
                cwd=root,
                env=environment,
            )
        )
        package, revision = locked_package(metadata["packages"], WINDOW_MANAGEMENT)
        return Path(package["manifest_path"]).resolve().parents[2], revision

    revision = locked_revision(root, WINDOW_MANAGEMENT)
    if manifest.is_symlink() or not manifest.is_file():
        raise ValueError("The captured source manifest must be a local file")
    repository = f"naviapps/{WINDOW_MANAGEMENT}"
    records = json.loads(manifest.read_bytes())
    if not isinstance(records, list) or any(not isinstance(entry, dict) for entry in records):
        raise ValueError("Expected a captured source manifest")
    entries = [
        (index, entry)
        for index, entry in enumerate(records)
        if entry.get("repository") == repository
    ]
    if len(entries) != 1:
        raise ValueError("Expected one captured WindowManagement source")
    index, entry = entries[0]
    kind = "pack" if "pack" in entry else "bundle"
    filename = f"{index}.{kind}"
    if (
        entry.keys() != {"repository", "revision", "url", "sha256", kind}
        or entry[kind] != filename
        or entry["revision"] != revision
        or entry["url"] != source_url(WINDOW_MANAGEMENT)
    ):
        raise ValueError("Captured WindowManagement source differs from the Cargo lock")
    payload = manifest.parent / filename
    mirror = payload.with_suffix(".git")
    if (
        payload.is_symlink()
        or not payload.is_file()
        or mirror.is_symlink()
        or not mirror.is_dir()
        or artifacts.file_sha256(payload) != entry["sha256"]
        or git(mirror, "rev-parse", "--is-bare-repository", "HEAD^{commit}").decode().splitlines()
        != ["true", revision]
    ):
        raise ValueError("Captured WindowManagement source or mirror differs from its receipt")
    return mirror, revision


def verify_fixture_pins(root):
    locks = [
        tomllib.loads((directory / "Cargo.lock").read_text(encoding="utf-8"))["package"]
        for directory in (root, root / FIXTURES / "host")
    ]
    for repository in (DESKTOP_APPLICATIONS, WINDOW_MANAGEMENT):
        for package in (repository, repository + "-windows"):
            sdk, fixture = (
                locked_package(lock, package, repository=repository)[1] for lock in locks
            )
            if fixture != sdk:
                raise ValueError(
                    f"Owned desktop fixture must use the SDK's locked {package} source"
                )


def build_desktop_fixtures(root, candidate, run):
    target = candidate / "cargo"
    executables = []
    for fixture, name in (
        ("host", "desktop_acceptance"),
        ("target-app", "test_owned_input_target"),
    ):
        manifest = root / FIXTURES / fixture / "Cargo.toml"
        run(*locked_fetch_args(notice_targets=()), "--manifest-path", manifest)
        run(
            "cargo",
            "build",
            "--locked",
            "--offline",
            "--release",
            "--target",
            TARGET,
            "--manifest-path",
            manifest,
            "--target-dir",
            target,
            "--bin",
            name,
        )
        filename = name + ".exe"
        executable = target / TARGET / "release" / filename
        windows.require_pe_machine(executable, "x64")
        executables.append(artifacts.stage_native(executable, candidate / filename))
    return tuple(executables)


def run_desktop(executable, evidence, run):
    output = evidence / "desktop"
    print(f"Owned desktop evidence: {output}", flush=True)
    run(executable, output, cwd=executable.parent)
    report = ordinary_file(evidence, "desktop/result.json")
    if json.loads(report.read_bytes()).get("status") != "passed":
        raise ValueError("Owned Windows desktop acceptance did not pass")
    return report


def accept(root, environment, *, desktop=False):
    if desktop and environment.get("GITHUB_ACTIONS") == "true":
        raise ValueError("Desktop effects require an owned interactive Windows desktop")
    commit = verify_snapshot(root)
    captured = vm.source_identity(environment, require_fingerprint=False)
    if captured is not None and captured[0] != commit:
        raise ValueError("Captured source differs from the Desktop Actions checkout")
    tool_inputs = support_inputs(root)
    output_parent = vm.artifacts_dir(environment) or root / ".native-build"
    if output_parent.is_symlink() or output_parent.is_junction():
        raise ValueError("Windows acceptance output requires its own directory")
    output_parent = output_parent.resolve()

    # Short disposable paths keep SDK dependencies and the independent fixture build isolated.
    with temporary_workspace(None, prefix="desktop-x64-") as work:
        work = work.resolve()
        parent = work / "actions"
        snapshot(root, commit, parent)
        verify_fixture_pins(parent)
        evidence = {}
        output_parent.mkdir(parents=True, exist_ok=True)
        output = Path(mkdtemp(dir=output_parent, prefix="desktop-actions-windows-")).resolve()

        def configure(selected):
            selected["CARGO_INCREMENTAL"] = "0"
            selected.pop("CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER", None)
            vm.set_value(selected, vm.Variable.ARTIFACTS_DIR, output)
            return selected

        def validate_dependencies(env):
            dependency, revision = dependency_source(parent, env)
            if git(dependency, "rev-parse", "HEAD^{commit}").decode().strip() != revision:
                raise ValueError("Resolved WindowManagement checkout differs from the Cargo lock")
            evidence["windowManagementSource"] = revision

        def desktop_fixture(_candidate, run):
            candidate = work / "consumer"
            candidate.mkdir()
            executables = build_desktop_fixtures(parent, candidate, run)
            evidence["desktopExecutables"] = artifacts.hashes(executables, candidate)
            if desktop:
                report = run_desktop(executables[0], output, run)
                evidence["desktopReportSha256"] = artifacts.file_sha256(report)
            if artifacts.hashes(executables, candidate) != evidence["desktopExecutables"]:
                raise ValueError("Rust desktop fixture binaries changed during acceptance")
            verify_snapshot(parent, commit)
            if verify_snapshot(root) != commit or support_inputs(root) != tool_inputs:
                raise ValueError(
                    "Desktop Actions sources or tools changed during Windows acceptance"
                )
            return evidence

        host = accept_x64(
            parent,
            c_fixture=read_section(parent, "checks")["bindings"]["abi_fixture"],
            configure_environment=configure,
            validate_dependencies=validate_dependencies,
            receipt_name=ACCEPTANCE_RECEIPT,
            sdk_fixture=desktop_fixture,
            require_fingerprint=False,
            c_flags=("/MT",),
            environment=environment,
        )
        print(f"Windows x64 Desktop Actions Rust and staged C acceptance passed on {host}.")
        print(f"Accepted Windows artifacts: {output}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "--desktop", action="store_true", help="Run the separate-process owned desktop fixture"
    )
    args = parser.parse_args(argv)
    if sys.platform != "win32":
        raise SystemExit("A Windows worker is required for x64 runtime acceptance")
    accept(ROOT, os.environ, desktop=args.desktop)


if __name__ == "__main__":
    main()
