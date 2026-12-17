#!/usr/bin/env python3
"""Verify Desktop Actions on Windows x64, with opt-in owned desktop effects."""

import argparse
import json
import os
import sys
import tomllib
from pathlib import Path

from sdk_tooling import artifacts
from sdk_tooling import vm_environment as vm
from sdk_tooling.cargo import locked_git_checkouts
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.windows_delivery import TARGET
from sdk_tooling.windows_rust_acceptance import FixtureInventory, RustAcceptance, fixture_executable
from sdk_tooling.workspaces import temporary_workspace

from distribution.sources import snapshot, verify_snapshot

ROOT = Path(__file__).resolve().parents[1]
DESKTOP_FIXTURES = ("desktop_acceptance", "test_owned_input_target")
ACCEPTANCE_RECEIPT = "desktop-actions-windows.json"


def verify_git_dependencies(root, environment):
    workspace = tomllib.loads((root / "Cargo.toml").read_text(encoding="utf-8"))["workspace"]
    pins = {
        name: workspace["dependencies"][name]
        for name in (
            "desktop-applications",
            "desktop-applications-windows",
            "window-management",
            "window-management-windows",
        )
    }
    locked_git_checkouts(root, pins, target=TARGET, environment=environment)
    return pins["window-management"]["rev"]


def build_desktop_fixtures(root, candidate, acceptance):
    target = root / "target"
    packages = tuple(f"--package={name}" for name in DESKTOP_FIXTURES)
    acceptance.build("--profile", "windows-fixture", *packages, target_dir=target, cwd=root)

    executables = []
    for name in DESKTOP_FIXTURES:
        filename = name + ".exe"
        executable = fixture_executable(target / TARGET / "windows-fixture", filename)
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

    acceptance = RustAcceptance(root, environment, disable_incremental=True)
    commit = acceptance.commit
    verify_snapshot(root, commit)

    with temporary_workspace(None, prefix="desktop-x64-") as work:
        source = work.resolve() / "actions"
        snapshot(root, commit, source)

        acceptance.fetch(cwd=source)
        dependency = verify_git_dependencies(source, acceptance.env)
        acceptance.check(
            "--workspace", *(f"--exclude={name}" for name in DESKTOP_FIXTURES), cwd=source
        )

        output = acceptance.output("desktop-actions-windows-")
        vm.set_value(acceptance.env, vm.Variable.ARTIFACTS_DIR, output)
        candidate = source.parent / "consumer"
        candidate.mkdir()
        executables = build_desktop_fixtures(source, candidate, acceptance)
        inventory = FixtureInventory(candidate, executables)
        receipt = {
            "windowManagementSource": dependency,
            "desktopExecutables": inventory.hashes,
        }
        if desktop:
            report = run_desktop(executables[0], output, acceptance.run)
            receipt["desktopReportSha256"] = artifacts.file_sha256(report)
            inventory.verify_unchanged("Rust desktop fixture binaries changed during acceptance")
        verify_snapshot(source, commit)
        verify_snapshot(root, commit)
        acceptance.verify_source(
            "Desktop Actions sources or tools changed during Windows acceptance"
        )
        acceptance.write_receipt(output / ACCEPTANCE_RECEIPT, receipt)
        print(f"Windows x64 Desktop Actions Rust acceptance passed on {acceptance.host}.")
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
