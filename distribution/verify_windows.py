#!/usr/bin/env python3
"""Verify Windows x64 packages and fixtures on an owned Windows worker."""

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from sdk_tooling import vm_environment as vm
from sdk_tooling.adapters import git, load, pinned_tooling, support_inputs
from sdk_tooling.artifacts import file_sha256
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.manifest import read_section, tooling_revision
from sdk_tooling.native_plan import ffi_product
from sdk_tooling.windows_delivery import RID, TARGET, X64Acceptance, locked_fetch_args
from sdk_tooling.workspaces import temporary_workspace

from distribution.nuget import (
    NUGET_CONFIG,
    WINDOWS_DEPENDENCY,
    WINDOWS_RECEIPT,
    check_dependency_version,
    managed_project,
    pack_sdk,
    package_declaration,
    verify_acceptance,
    window_management_package_path,
)
from distribution.sources import (
    WINDOW_MANAGEMENT,
    locked_package,
    locked_revision,
    snapshot,
    source_url,
    verify_snapshot,
)

ROOT = Path(__file__).resolve().parents[1]
SDK_TOOLING_URL = "https://github.com/naviapps/sdk-tooling.git"
DESKTOP = Path("fixtures/acceptance/windows/host/DesktopActions.WindowsAcceptance.csproj")
DESKTOP_TARGET = "test_owned_input_target"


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
        or file_sha256(bundle) != entry["sha256"]
        or git(mirror, "rev-parse", "HEAD^{commit}").decode().strip() != revision
    ):
        raise ValueError("Captured WindowManagement bundle or mirror differs from its receipt")
    return mirror, revision


def build_sdk(native, selected, tools, environment, host):
    selected("c_headers").prepare_generated(native.root, env=environment)
    windows = selected("windows")
    directory = windows.build_library(native, environment, tools, "x64", native_host=host)
    verified, receipt = windows.verify_artifact(native, "x64", environment=environment)
    toolchain = {
        "backend": "msvc",
        "host": windows.MSVC_TARGETS[host],
        "target": TARGET,
    }
    if verified != directory or receipt.get("toolchain") != toolchain:
        raise ValueError("Windows x64 artifact differs from the selected host build")
    return directory


def binding_fixture(root, checks, name):
    return ordinary_file(root.resolve(strict=True), checks["bindings"][name])


def nuget_fixtures(root, config, *, require_reflection_free=False):
    root = root.resolve(strict=True)
    values = config.get("fixtures")
    if not isinstance(values, list) or not values:
        raise ValueError("Select at least one NuGet consumer fixture")
    paths = [ordinary_file(root, value) for value in values]
    fixtures = [(path, path.name == "ReflectionFreeConsumer.cs") for path in paths]
    if require_reflection_free and (
        len(fixtures) < 2 or sum(reflection_free for _, reflection_free in fixtures) != 1
    ):
        raise ValueError("Declare ordinary and reflection-free NuGet consumer fixtures")
    return fixtures


def check_c_fixture(native, selected, directory, checks):
    selected("binding_checks").check_c(
        source=binding_fixture(native.root, checks, "abi_fixture"),
        include_dirs=(native.ffi / "include",),
        library=directory / (native.library + ".dll"),
        work_parent=native.root / ".native-build",
        argv=["--windows-architecture", "x64"],
    )


def run_managed_fixture(native, selected, dotnet, environment, directory, sources, project, *args):
    with temporary_workspace(native.root, prefix="managed-") as output:
        selected("dotnet").build_managed(
            dotnet,
            project,
            cwd=native.root,
            env=environment,
            nuget_config=native.root / NUGET_CONFIG,
            sources=sources,
            properties={
                "RuntimeIdentifier": RID,
                "UseAppHost": "false",
                "UseSharedCompilation": "false",
                # Keep the value unchanged when MSBuild evaluates it for style checks.
                "OutDir": f"{output}{os.sep}",
            },
            verify_style=True,
        )
        dll = native.library + ".dll"
        selected("artifacts").stage_native(directory / dll, output / dll)
        if project == native.root / DESKTOP:
            target = native.root / "target"
            cargo = [
                "cargo",
                "build",
                "--locked",
                "--offline",
                "--target",
                TARGET,
                "--target-dir",
                target,
                "--manifest-path",
                native.root / "fixtures/acceptance/windows/target-app/Cargo.toml",
            ]
            subprocess.run(cargo, cwd=native.root, env=environment, check=True)
            executable = target / TARGET / "debug" / (DESKTOP_TARGET + ".exe")
            selected("windows").require_pe_machine(executable, "x64")
            selected("artifacts").stage_native(executable, output / executable.name)
        subprocess.run(
            [dotnet, str(output / (project.stem + ".dll")), *map(str, args)],
            cwd=native.root,
            env=environment,
            check=True,
        )


def check_installed_package(
    selected, dotnet, environment, native, name, package, fixture, *depends, native_aot=False
):
    if package.name != f"{name}.{native.version}.nupkg":
        raise ValueError("The declared consumer package ID differs from the verified package")
    properties = {
        "Nullable": "enable",
        "TreatWarningsAsErrors": "true",
        "UseSharedCompilation": "false",
    }
    optional = {}
    if native_aot:
        properties["DefineConstants"] = "NATIVE_AOT_FIXTURE"
        optional["native_aot"] = True
    selected("nuget").run_isolated_consumer(
        dotnet,
        packages=[package, *depends],
        references={name: native.version},
        source=fixture.read_text(encoding="utf-8"),
        work_parent=native.root / ".native-build/packages",
        env=environment,
        runtime=RID,
        properties=properties,
        **optional,
    )


def publish_acceptance(stage, destination, artifacts, receipt):
    verify_acceptance(stage, artifacts, receipt)
    with artifacts.build_lock(destination.parent):
        if destination.exists() or destination.is_symlink():
            verify_acceptance(destination, artifacts)
        artifacts.publish(
            stage, destination, lambda: verify_acceptance(destination, artifacts, receipt)
        )


def accept(
    root,
    environment,
    host,
    tools,
    dotnet,
    selected,
    desktop,
    *,
    native_aot=False,
    export_native=False,
):
    artifacts = selected("artifacts")
    base = root / ".native-build"
    base.mkdir(exist_ok=True)
    if base.is_symlink():
        raise ValueError("The native build directory must not be a symlink")
    artifact_root = vm.artifacts_dir(environment)
    if export_native and (artifact_root is None or desktop or not native_aot):
        raise ValueError(
            "Combined native export requires an owned artifact root and the Native AOT fixture"
        )
    result = (artifact_root or base) / (
        "sdk-windows" if export_native else "desktop-actions-win-x64"
    )
    commit = verify_snapshot(root)
    tool_inputs = support_inputs(root)

    # Keep nested Cargo paths short even when the Windows checkout path is long.
    with temporary_workspace(None, prefix="desktop-x64-") as work:
        parent, child = work / "actions", work / "window"
        snapshot(root, commit, parent)
        env = dict(
            environment,
            NUGET_PACKAGES=str(work / "nuget-cache"),
            RUSTUP_AUTO_INSTALL="0",
            CARGO_INCREMENTAL="0",
        )
        subprocess.run(locked_fetch_args(), cwd=parent, env=env, check=True)
        dependency, dependency_revision = dependency_source(parent, env)
        snapshot(dependency, dependency_revision, child)
        actions = ffi_product(parent)
        window_tooling = work / "window-tooling"
        # The companion NuGet is later verified with the dependency SDK's own tooling.
        window_tooling_revision = tooling_revision(child)
        if window_tooling_revision is None:
            raise ValueError("WindowManagement must declare its SDK Tooling revision")
        window_selected = pinned_tooling(
            window_tooling, repository_url=SDK_TOOLING_URL, revision=window_tooling_revision
        )
        window = window_selected("native_plan").ffi_product(child)
        actions_checks = read_section(parent, "checks")
        window_checks = read_section(child, "checks")
        actions_package_id, actions_nuget = package_declaration(actions_checks)
        project = managed_project(parent, actions_package_id)
        check_dependency_version(project, window)
        subprocess.run(locked_fetch_args(), cwd=child, env=env, check=True)
        window_binary = build_sdk(window, window_selected, tools, env, host)
        check_c_fixture(window, window_selected, window_binary, window_checks)
        window_package = window_selected("nuget").pack_declared(
            child, (RID,), environment=env, native=window
        )
        if window_package != window_management_package_path(window):
            raise ValueError("WindowManagement packer did not return the locked package path")
        window_package_id, window_nuget = package_declaration(window_checks)
        for fixture, _ in nuget_fixtures(child, window_nuget):
            check_installed_package(
                window_selected,
                dotnet,
                env,
                window,
                window_package_id,
                window_package,
                fixture,
            )
        feed = window_package.parent
        actions_binary = build_sdk(actions, selected, tools, env, host)
        subprocess.run(
            ["cargo", "test", "--workspace", "--locked", "--offline", "--target", TARGET],
            cwd=parent,
            env=env,
            check=True,
        )
        check_c_fixture(actions, selected, actions_binary, actions_checks)
        run_managed_fixture(
            actions,
            selected,
            dotnet,
            env,
            actions_binary,
            (feed,),
            binding_fixture(parent, actions_checks, "dotnet_project"),
        )

        result.parent.mkdir(parents=True, exist_ok=True)
        with temporary_workspace(result.parent, prefix="accepted-") as staging:
            stage = staging / result.name
            stage.mkdir()
            if desktop:
                # Use and capture only the separate owned Win32 fixture process.
                desktop_output = stage / "desktop-acceptance"
                try:
                    run_managed_fixture(
                        actions,
                        selected,
                        dotnet,
                        env,
                        actions_binary,
                        (feed,),
                        actions.root / DESKTOP,
                        desktop_output,
                    )
                except subprocess.CalledProcessError:
                    if desktop_output.is_dir() and artifact_root is not None:
                        diagnostics = Path(
                            tempfile.mkdtemp(
                                prefix="desktop-actions-x64-failure-", dir=result.parent
                            )
                        )
                        for name in ("failure.json", "failure-desktop.png", "capture-error.txt"):
                            source = desktop_output / name
                            if source.is_file() and not source.is_symlink():
                                shutil.copyfile(source, diagnostics / name)
                    raise
            actions_package = pack_sdk(
                actions, selected, [RID], project=project, sources=[feed], environment=env
            )
            for fixture, reflection_free in nuget_fixtures(
                parent, actions_nuget, require_reflection_free=True
            ):
                check_installed_package(
                    selected,
                    dotnet,
                    env,
                    actions,
                    actions_package_id,
                    actions_package,
                    fixture,
                    window_package,
                    native_aot=native_aot and reflection_free,
                )

            verify_snapshot(root, commit)
            verify_snapshot(window_tooling, window_tooling_revision)
            if support_inputs(root) != tool_inputs:
                raise ValueError("The SDK build tools changed during Windows acceptance")
            for label, sdk, source, binary, package, load_tool in (
                ("sdk", actions, commit, actions_binary, actions_package, selected),
                (
                    "window-dependency",
                    window,
                    dependency_revision,
                    window_binary,
                    window_package,
                    window_selected,
                ),
            ):
                verify_snapshot(sdk.root, source)
                _, native_receipt = load_tool("windows").verify_artifact(
                    sdk, "x64", environment=env
                )
                receipt_digest = file_sha256(binary / "native-build.json")
                package_receipt = package.with_suffix(".nupkg.json")
                packed = json.loads(package_receipt.read_bytes())
                if (
                    packed.get("runtimes") != [RID]
                    or packed.get("sha256") != file_sha256(package)
                    or packed.get("nativeReceipts", {}).get(RID) != receipt_digest
                ):
                    raise ValueError(
                        "Windows x64 package differs from its accepted native artifact"
                    )
                if export_native:
                    native_destination = stage if label == "sdk" else stage / WINDOWS_DEPENDENCY
                else:
                    native_destination = stage / (label + "-windows")
                    for filename in (package, package_receipt):
                        target = stage / (label + "-packages") / filename.name
                        target.parent.mkdir(exist_ok=True)
                        shutil.copyfile(filename, target)
                staged_binary = native_destination / RID
                shutil.copytree(binary, staged_binary)
                if artifacts.hashes(artifacts.files(staged_binary), staged_binary) != (
                    native_receipt["outputs"] | {"native-build.json": receipt_digest}
                ):
                    raise ValueError("Export changed the accepted Windows native build")

            receipt = {
                "schema": 1,
                "runtime": RID,
                "target": TARGET,
                "host": host,
                "executionMode": "x64-emulation" if host == "arm64" else "native",
                "desktopFixtureExecuted": desktop,
                "source": commit,
                "windowManagementSource": dependency_revision,
                "toolInputs": tool_inputs,
                "outputs": artifacts.hashes(artifacts.files(stage), stage),
            }
            if native_aot:
                receipt["nativeAotFixtureExecuted"] = True
            artifacts.write_json(stage / WINDOWS_RECEIPT, receipt)
            publish_acceptance(stage, result, artifacts, receipt)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--desktop", action="store_true", help="Run the separate-process owned desktop fixture"
    )
    parser.add_argument(
        "--native-aot", action="store_true", help="Publish and run the win-x64 Native AOT consumer"
    )
    parser.add_argument(
        "--export-native", action="store_true", help="Export both accepted native builds for NuGet"
    )
    args = parser.parse_args(argv)
    if sys.platform != "win32":
        raise SystemExit("An owned Windows worker is required for runtime acceptance")
    worker = X64Acceptance(ROOT)
    accept(
        ROOT,
        worker.env,
        worker.host,
        worker.tools,
        worker.dotnet,
        load,
        args.desktop,
        native_aot=args.native_aot,
        export_native=args.export_native,
    )
    print("Windows x64 SDK package and runtime acceptance passed.")


if __name__ == "__main__":
    main()
