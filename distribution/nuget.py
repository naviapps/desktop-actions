"""Select the managed project and retained files for the SDK package driver."""

import json
import re
import subprocess
import xml.etree.ElementTree as ET
from pathlib import Path

from sdk_tooling.distribution import ordinary_file, run_nuget_packer
from sdk_tooling.windows_delivery import RID

DOTNET = Path("bindings/dotnet")
NUGET_CONFIG = DOTNET / "NuGet.Config"
WINDOW_MANAGEMENT_PACKAGE_ID = "NaviApps.WindowManagement"
WINDOWS_RECEIPT = "acceptance.json"
WINDOWS_DEPENDENCY = "dependencies/window-management"


def package_declaration(checks):
    config = checks["nuget"]
    package_id = config.get("package_id") if isinstance(config, dict) else None
    if not isinstance(package_id, str) or not re.fullmatch(
        r"[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*", package_id
    ):
        raise ValueError("Declare the NuGet package ID for the consumer fixtures")
    return package_id, config


def managed_project(root, package_id):
    return ordinary_file(
        root.resolve(strict=True), DOTNET / "src" / package_id / f"{package_id}.csproj"
    )


def check_dependency_version(project, dependency):
    requirements = [
        ref.get("Version")
        for ref in ET.parse(project).findall(".//PackageReference")
        if ref.get("Include") == WINDOW_MANAGEMENT_PACKAGE_ID
    ]
    if requirements != [f"[{dependency.version}]"]:
        raise ValueError("Managed WindowManagement version differs from the locked Rust SDK")


def window_management_package_path(native):
    name = f"{WINDOW_MANAGEMENT_PACKAGE_ID}.{native.version}.nupkg"
    return native.root / ".native-build/packages" / name


def pack_window_management(native, command, runtimes, result, environment):
    def pack(*arguments):
        subprocess.run([*command, *arguments], cwd=native.root, env=environment, check=True)

    package = window_management_package_path(native)
    if run_nuget_packer(pack, runtimes, result) != [package.name]:
        raise ValueError("WindowManagement packer did not return the locked package filename")
    return package


def verify_acceptance(directory, artifacts, expected=None):
    receipt_path = directory / WINDOWS_RECEIPT
    if directory.is_symlink() or receipt_path.is_symlink():
        raise ValueError("Use an ordinary Windows acceptance destination")
    record = json.loads(receipt_path.read_bytes())
    inputs = artifacts.hashes(
        [p for p in artifacts.files(directory) if p != receipt_path], directory
    )
    if (
        record.get("schema") != 1
        or record.get("runtime") != RID
        or record.get("outputs") != inputs
        or (expected is not None and expected != record)
    ):
        raise ValueError("Windows x64 acceptance output differs from its receipt")
    return record


def pack_sdk(native, selected, runtimes, *, project, sources=(), environment=None):
    root = native.root
    nuget = selected("nuget")
    files = {
        "LICENSE": root / "LICENSE",
        "README.md": root / DOTNET / "README.md",
        **nuget.retained_notice_files(root / "ThirdParty", "ThirdParty"),
    }
    return nuget.pack_native(
        native,
        project=project,
        package_files=files,
        nuget_config=root / NUGET_CONFIG,
        input_files=[
            root / "sdk-tooling.toml",
            root / "mise.toml",
            root / "distribution/pack_nuget.py",
            root / "distribution/nuget.py",
            root / "distribution/prepare_dependencies.py",
            root / "distribution/sources.py",
            root / "distribution/verify_macos.py",
            root / "distribution/verify_windows.py",
        ],
        runtimes=runtimes,
        sources=sources,
        environment=environment,
    )
