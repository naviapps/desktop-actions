"""Select immutable SDK dependency sources and verify detached checkouts."""

import re
import tomllib
from pathlib import Path

from sdk_tooling.adapters import git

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
    """Detach exact Git objects in a private build directory."""
    local_repository = Path(source).is_dir()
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
