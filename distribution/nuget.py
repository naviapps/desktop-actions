"""Select the managed project and retained files for the SDK package driver."""

import json
import re
import subprocess
import tomllib
import xml.etree.ElementTree as ET
from pathlib import Path

from sdk_tooling.adapters import git
from sdk_tooling.distribution import ordinary_file
from sdk_tooling.manifest import manifest_path
from sdk_tooling.windows_delivery import RID

DOTNET = Path("bindings/dotnet")
NUGET_CONFIG = DOTNET / "NuGet.Config"
WINDOW_MANAGEMENT = "naviapps/window-management"
WINDOW_MANAGEMENT_URL = f"https://github.com/{WINDOW_MANAGEMENT}.git"
WINDOW_MANAGEMENT_PACKAGE_ID = "NaviApps.WindowManagement"
WINDOW_MANAGEMENT_SOURCE = re.compile(
    rf"git\+{re.escape(WINDOW_MANAGEMENT_URL)}\?rev=([a-f0-9]{{40}})#\1"
)
WINDOWS_RECEIPT = "acceptance.json"
WINDOWS_DEPENDENCY = "dependencies/window-management"


def snapshot(source, revision, destination):
    """Detach exact Git objects in a private build directory."""
    local_repository = source != WINDOW_MANAGEMENT_URL and not Path(source).is_file()
    if local_repository:
        require_revision(source, revision)
    git(
        None,
        "clone",
        "--no-local",
        "--no-checkout",
        "--config",
        "core.autocrlf=false",
        "--config",
        "core.longpaths=true",
        "--",
        str(source),
        str(destination),
    )
    try:
        require_revision(destination, revision)
    except ValueError:
        if not local_repository:
            raise
        # A local repository can retain a pinned object without advertising it in a ref.
        git(destination, "fetch", "--no-tags", "origin", revision)
        require_revision(destination, revision)
    git(destination, "checkout", "--detach", revision)
    verify_snapshot(destination, revision)


def require_revision(source, revision):
    try:
        actual = git(source, "rev-parse", revision + "^{commit}").decode().strip()
    except RuntimeError as error:
        raise ValueError("The SDK source differs from its immutable revision") from error
    if actual != revision:
        raise ValueError("The SDK source differs from its immutable revision")


def verify_snapshot(root, revision=None):
    status = git(root, "status", "--porcelain=v2", "-z", "--branch", "--no-ahead-behind", "-uall")
    records = status.rstrip(b"\0").split(b"\0")
    prefix = b"# branch.oid "
    head = next((record[len(prefix) :] for record in records if record.startswith(prefix)), b"")
    if (
        not re.fullmatch(rb"[a-f0-9]{40}(?:[a-f0-9]{24})?", head)
        or (revision is not None and head != revision.encode())
        or any(not record.startswith(b"# ") for record in records)
    ):
        raise ValueError("The SDK checkout differs from its accepted revision")
    return head.decode("ascii")


def window_management_package(packages):
    matches = [p for p in packages if p["name"] == "window-management"]
    if len(matches) != 1 or not (
        revision := WINDOW_MANAGEMENT_SOURCE.fullmatch(matches[0].get("source") or "")
    ):
        raise ValueError("Exactly one immutable WindowManagement dependency is required")
    return matches[0], revision[1]


def locked_window_management_revision(root):
    lock = tomllib.loads((root / "Cargo.lock").read_text(encoding="utf-8"))
    return window_management_package(lock["package"])[1]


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


def pack_window_management(native, command, runtimes, result, environment):
    subprocess.run(
        [
            *command,
            *(argument for rid in runtimes for argument in ("--runtime", rid)),
            "--result",
            result,
        ],
        cwd=native.root,
        env=environment,
        check=True,
    )
    name = f"{WINDOW_MANAGEMENT_PACKAGE_ID}.{native.version}.nupkg"
    if result.read_text(encoding="utf-8") != name:
        raise ValueError("WindowManagement packer did not return the locked package filename")
    return native.root / ".native-build/packages" / name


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
            manifest_path(root, "checks"),
            root / "mise.toml",
            root / "distribution/pack_nuget.py",
            root / "distribution/nuget.py",
            root / "distribution/verify_macos.py",
            root / "distribution/verify_windows.py",
        ],
        runtimes=runtimes,
        sources=sources,
        environment=environment,
    )
