"""Select immutable SDK dependency sources and verify detached checkouts."""

import re
import tomllib
from pathlib import Path

from sdk_tooling.adapters import git
from sdk_tooling.git_context import checkout_status, repository_environment

DESKTOP_APPLICATIONS = "desktop-applications"
WINDOW_MANAGEMENT = "window-management"


def source_url(name):
    return f"https://github.com/naviapps/{name}.git"


def locked_package(packages, name, *, repository=None):
    matches = [package for package in packages if package["name"] == name]
    pattern = rf"git\+{re.escape(source_url(repository or name))}\?rev=([a-f0-9]{{40}})#\1"
    if len(matches) != 1 or not (revision := re.fullmatch(pattern, matches[0].get("source") or "")):
        raise ValueError(f"Exactly one immutable {name} dependency is required")
    return matches[0], revision[1]


def locked_revision(root, name):
    lock = tomllib.loads((root / "Cargo.lock").read_text(encoding="utf-8"))
    return locked_package(lock["package"], name)[1]


def snapshot(source, revision, destination):
    """Fetch only the pinned checkout for a private build."""
    if not re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", revision):
        raise ValueError("The SDK source requires a full commit SHA")
    destination.mkdir()
    object_format = "sha1" if len(revision) == 40 else "sha256"
    git(destination, "init", "--quiet", "--template=", "--object-format=" + object_format)
    git(destination, "config", "core.autocrlf", "false")
    git(destination, "config", "core.longpaths", "true")
    try:
        fetch_revision(destination, source, revision)
    except RuntimeError as error:
        raise ValueError("The SDK source differs from its immutable revision") from error
    git(destination, "checkout", "--detach", revision)
    verify_snapshot(destination, revision)


def fetch_revision(destination, source, revision):
    location = str(source)
    if "://" not in location:
        location = str(Path(location).absolute())
    git(
        destination,
        "fetch",
        "--depth=1",
        "--no-tags",
        "--no-recurse-submodules",
        "--",
        location,
        revision,
    )


def verify_snapshot(root, revision=None):
    head, dirty = checkout_status(root, env=repository_environment(), isolated=True)
    if (
        dirty
        or not re.fullmatch(r"[a-f0-9]{40}(?:[a-f0-9]{24})?", head or "")
        or (revision is not None and head != revision)
    ):
        raise ValueError("The SDK checkout differs from its accepted revision")
    return head
