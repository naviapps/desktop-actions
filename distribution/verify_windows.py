#!/usr/bin/env python3
"""Verify Desktop Actions on Windows x64, with opt-in owned desktop effects."""

import argparse
import json
import re
import shutil
import subprocess
import sys
import tomllib
from pathlib import Path
from tempfile import mkdtemp

from sdk_tooling import artifacts, c_compiler, windows
from sdk_tooling import vm_environment as vm
from sdk_tooling.adapters import git, support_inputs
from sdk_tooling.c_headers import prepare_generated
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.manifest import read_section
from sdk_tooling.native_plan import ffi_product
from sdk_tooling.windows_delivery import RID, TARGET, locked_fetch_args, stage_verified_library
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
    entries = [e for e in json.loads(manifest.read_bytes()) if e["repository"] == repository]
    if len(entries) != 1:
        raise ValueError("Expected one captured WindowManagement source")
    entry = entries[0]
    if (
        entry["revision"] != revision
        or entry["url"] != source_url(WINDOW_MANAGEMENT)
        or not re.fullmatch(r"[0-9]+\.bundle", entry["bundle"])
    ):
        raise ValueError("Captured WindowManagement source differs from the Cargo lock")
    bundle = manifest.parent / entry["bundle"]
    mirror = bundle.with_suffix(".git")
    if (
        bundle.is_symlink()
        or not bundle.is_file()
        or mirror.is_symlink()
        or not mirror.is_dir()
        or artifacts.file_sha256(bundle) != entry["sha256"]
        or git(mirror, "rev-parse", "HEAD^{commit}").decode().strip() != revision
    ):
        raise ValueError("Captured WindowManagement bundle or mirror differs from its receipt")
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


def build_desktop_fixtures(root, env, candidate):
    target = candidate / "cargo"
    executables = []
    for fixture, name in (
        ("host", "desktop_acceptance"),
        ("target-app", "test_owned_input_target"),
    ):
        manifest = root / FIXTURES / fixture / "Cargo.toml"
        subprocess.run(
            (*locked_fetch_args(notice_targets=()), "--manifest-path", manifest),
            cwd=root,
            env=env,
            check=True,
        )
        subprocess.run(
            (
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
            ),
            cwd=root,
            env=env,
            check=True,
        )
        filename = name + ".exe"
        executable = target / TARGET / "release" / filename
        windows.require_pe_machine(executable, "x64")
        executables.append(artifacts.stage_native(executable, candidate / filename))
    return tuple(executables)


def run_desktop(executable, output_parent, *, env):
    attempt = Path(mkdtemp(dir=output_parent, prefix="desktop-actions-desktop-"))
    output = attempt / "desktop"
    print(f"Owned desktop evidence: {output}", flush=True)
    subprocess.run((executable, output), cwd=executable.parent, env=env, check=True)
    report = ordinary_file(attempt, "desktop/result.json")
    if json.loads(report.read_bytes()).get("status") != "passed":
        raise ValueError("Owned Windows desktop acceptance did not pass")
    return report


def check_c_fixture(native, built, receipt, tools, candidate, env):
    library, import_library = stage_verified_library(native, built, candidate, receipt)
    fixture = candidate / "abi.exe"
    checks = read_section(native.root, "checks")
    c_compiler.compile_c(
        ordinary_file(native.root, checks["bindings"]["abi_fixture"]),
        output=fixture,
        compiler=[tools / "cl.exe"],
        include_dirs=[native.ffi / "include"],
        libraries=[import_library],
        flags=("/MT",),
        style="msvc",
        standard="c17",
        cwd=candidate,
        env=env,
    )
    windows.require_pe_machine(fixture, "x64")
    subprocess.run((fixture,), cwd=candidate, env=env, check=True)
    expected = {file.name: receipt["outputs"][file.name] for file in (library, import_library)}
    if artifacts.hashes((library, import_library), candidate) != expected:
        raise ValueError("Staged Windows files changed during C acceptance")


def retain_native(built, receipt, destination, acceptance):
    receipt_name = "native-build.json"
    expected = receipt["outputs"] | {receipt_name: artifacts.file_sha256(built / receipt_name)}
    record = acceptance | {"nativeInventory": expected}

    def verify(directory, selected=None):
        delivered = json.loads(ordinary_file(directory, "acceptance.json").read_bytes())
        binary = directory / RID
        if (
            (selected is not None and delivered != selected)
            or not binary.is_dir()
            or binary.is_symlink()
            or binary.is_junction()
            or artifacts.hashes(artifacts.files(binary), binary) != delivered["nativeInventory"]
        ):
            raise ValueError("Retained Windows files differ from the accepted build")

    with (
        artifacts.build_lock(destination.parent),
        temporary_workspace(destination.parent, prefix="desktop-actions-native-") as work,
    ):
        stage = work / "accepted"
        result = stage / RID
        shutil.copytree(built, result, symlinks=True)
        artifacts.write_json(stage / "acceptance.json", record)
        verify(stage, record)
        if destination.is_symlink() or destination.is_junction():
            raise ValueError("Windows native evidence requires its own directory")
        if destination.exists():
            verify(destination)
        artifacts.publish(stage, destination, lambda: verify(destination, record))


def accept(root, environment, host, tools, *, desktop=False):
    if desktop and environment.get("GITHUB_ACTIONS") == "true":
        raise ValueError("Desktop effects require an owned interactive Windows desktop")
    commit = verify_snapshot(root)
    tool_inputs = support_inputs(root)
    env = dict(environment, RUSTUP_AUTO_INSTALL="0", CARGO_INCREMENTAL="0")
    env.pop("CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER", None)

    # Short disposable paths keep SDK dependencies and the independent fixture build isolated.
    with temporary_workspace(None, prefix="desktop-x64-") as work:
        parent = work / "actions"
        snapshot(root, commit, parent)
        verify_fixture_pins(parent)
        subprocess.run(locked_fetch_args(), cwd=parent, env=env, check=True)
        dependency, dependency_revision = dependency_source(parent, env)
        if git(dependency, "rev-parse", "HEAD^{commit}").decode().strip() != dependency_revision:
            raise ValueError("Resolved WindowManagement checkout differs from the Cargo lock")
        native = ffi_product(parent)
        prepare_generated(parent, env=env)
        built = windows.build_library(native, env, tools, "x64", native_host=host)
        workspace = ("--workspace", "--locked", "--offline", "--target", TARGET)
        subprocess.run(("cargo", "test", *workspace), cwd=parent, env=env, check=True)
        verified, receipt = windows.verify_artifact(native, "x64", environment=env)
        toolchain = {"backend": "msvc", "host": windows.MSVC_TARGETS[host], "target": TARGET}
        if verified != built or receipt.get("toolchain") != toolchain:
            raise ValueError("Windows x64 artifact differs from the selected host build")

        candidate = work / "consumer"
        candidate.mkdir()
        check_c_fixture(native, built, receipt, tools, candidate, env)
        executables = build_desktop_fixtures(parent, env, candidate)
        executable_hashes = artifacts.hashes(executables, candidate)
        output_parent = vm.artifacts_dir(env) or root / ".native-build"
        if output_parent.is_symlink() or output_parent.is_junction():
            raise ValueError("Windows acceptance output requires its own directory")
        output_parent = output_parent.resolve()
        if desktop:
            output_parent.mkdir(parents=True, exist_ok=True)
            report = run_desktop(executables[0], output_parent, env=env)
        if artifacts.hashes(executables, candidate) != executable_hashes:
            raise ValueError("Rust desktop fixture binaries changed during acceptance")
        verify_snapshot(parent, commit)
        if verify_snapshot(root) != commit or support_inputs(root) != tool_inputs:
            raise ValueError("Desktop Actions sources or tools changed during Windows acceptance")
        if windows.verify_artifact(native, "x64", environment=env) != (built, receipt):
            raise ValueError("The Windows native build changed during acceptance")

        acceptance = {
            "source": commit,
            "windowManagementSource": dependency_revision,
            "host": host,
            "target": TARGET,
            "desktopExecutables": executable_hashes,
        }
        if desktop:
            acceptance["desktopReportSha256"] = artifacts.file_sha256(report)
        retain_native(built, receipt, output_parent / "desktop-actions-native-win-x64", acceptance)
        print(f"Windows x64 Desktop Actions Rust and staged C acceptance passed on {host}.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "--desktop", action="store_true", help="Run the separate-process owned desktop fixture"
    )
    args = parser.parse_args(argv)
    if sys.platform != "win32":
        raise SystemExit("A Windows worker is required for x64 runtime acceptance")
    host = windows.host_architecture()
    env, tools = windows.native_msvc_environment(host, target_architecture="x64")
    accept(ROOT, env, host, tools, desktop=args.desktop)


if __name__ == "__main__":
    main()
