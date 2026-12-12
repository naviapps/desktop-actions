"""Pack both macOS runtimes and exercise the independent NuGet consumers."""

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

from sdk_tooling.adapters import git, load, tooling_command
from sdk_tooling.c_headers import prepare_generated
from sdk_tooling.dotnet import subprocess_environment
from sdk_tooling.manifest import read_section
from sdk_tooling.native_plan import ffi_product
from sdk_tooling.windows_delivery import RID
from sdk_tooling.workspaces import temporary_workspace
from sdk_tooling.xcframework import xcframework

from distribution.nuget import (
    WINDOW_MANAGEMENT_URL,
    WINDOWS_DEPENDENCY,
    check_dependency_version,
    locked_window_management_revision,
    managed_project,
    pack_sdk,
    pack_window_management,
    package_declaration,
    snapshot,
    verify_acceptance,
    verify_snapshot,
)

MACOS_RUNTIMES = ("osx-arm64", "osx-x64")
MACOS_FEED = Path(".native-build/macos-packages")


def pack_pair(root, runtimes, work, *, dependency_source=None):
    revision = locked_window_management_revision(root)
    dependency = work / "window-management"
    source = dependency_source.resolve(strict=True) if dependency_source else WINDOW_MANAGEMENT_URL
    snapshot(source, revision, dependency)
    metadata = ffi_product(dependency)
    package_id, _ = package_declaration(read_section(root, "checks"))
    project = managed_project(root, package_id)
    check_dependency_version(project, metadata)

    artifacts = load("artifacts")
    handoff = root / ".native-build/windows"
    accepted = None
    if RID in runtimes:
        accepted = verify_acceptance(handoff, artifacts)
        commit = git(root, "rev-parse", "HEAD^{commit}").decode().strip()
        if accepted.get("source") != commit or accepted.get("windowManagementSource") != revision:
            raise ValueError("Windows native export differs from the locked SDK revisions")
        if accepted.get("nativeAotFixtureExecuted") is not True:
            raise ValueError("Windows native export requires a successful Native AOT fixture")
        shutil.copytree(
            handoff / WINDOWS_DEPENDENCY / RID,
            dependency / ".native-build/windows" / RID,
            symlinks=True,
        )

    # Each artifact uses the tool revision that produced its native receipt.
    environment = subprocess_environment()
    environment["NUGET_PACKAGES"] = str(work / "restore")
    dependency_environment = environment | {"MISE_TRUSTED_CONFIG_PATHS": str(dependency)}
    dependency_tooling = ["mise", "run", "sdk-tooling", "--"]
    subprocess.run(
        [*dependency_tooling, "c-headers", "check"],
        cwd=dependency,
        env=dependency_environment,
        check=True,
    )
    dependency_package = pack_window_management(
        metadata,
        [*dependency_tooling, "distribution", "pack-nuget"],
        runtimes,
        work / "window-package.txt",
        dependency_environment,
    )
    verify_snapshot(dependency, revision)
    prepare_generated(root, env=environment)
    package = pack_sdk(
        xcframework(root),
        load,
        runtimes,
        project=project,
        sources=[dependency_package.parent],
        environment=environment,
    )
    if accepted is not None:
        for archive, native_path in (
            (package, f"{RID}/native-build.json"),
            (dependency_package, f"{WINDOWS_DEPENDENCY}/{RID}/native-build.json"),
        ):
            receipt = json.loads(archive.with_suffix(".nupkg.json").read_bytes())
            if receipt["nativeReceipts"][RID] != accepted["outputs"][native_path]:
                raise ValueError("Packed DLL differs from the accepted Windows native build")
        verify_acceptance(handoff, artifacts, accepted)
    return package, dependency_package, environment


def retain_macos_feed(destination, packages):
    artifacts = load("artifacts")
    with artifacts.build_lock(destination.parent):
        if destination.exists() or destination.is_symlink():
            raise ValueError("Move the existing macOS feed before retaining a candidate")
        with temporary_workspace(destination.parent, prefix="macos-feed-") as stage:
            nuget = load("nuget")
            for package in packages:
                nuget.package_snapshot(
                    package, runtimes=MACOS_RUNTIMES, staged=stage / package.name
                )
            stage.rename(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument(
        "--window-management-source",
        type=Path,
        help="Local repository, mirror or Git bundle instead of the public repository",
    )
    parser.add_argument(
        "--retain-packages", action="store_true", help=f"Keep a verified local feed at {MACOS_FEED}"
    )
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("The macOS NuGet consumers require a macOS host")

    root = Path(__file__).resolve().parents[1]
    destination = root / MACOS_FEED
    if args.retain_packages and (destination.exists() or destination.is_symlink()):
        parser.error("Move the existing macOS feed before retaining a candidate")
    with temporary_workspace(None, prefix="desktop-actions-nuget-") as work:
        candidate = work / "desktop-actions"
        snapshot(root, git(root, "rev-parse", "HEAD^{commit}").decode().strip(), candidate)
        package, dependency_package, environment = pack_pair(
            candidate, MACOS_RUNTIMES, work, dependency_source=args.window_management_source
        )
        subprocess.run(
            tooling_command(
                "nuget-consumer", package, "--dependency", dependency_package, root=candidate
            ),
            cwd=candidate,
            env=environment,
            check=True,
        )
        if args.retain_packages:
            retain_macos_feed(destination, (package, dependency_package))
            print(f"Verified macOS feed: {destination}")


if __name__ == "__main__":
    main()
