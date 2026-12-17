"""Prepare and verify detached SDK source checkouts."""

import re
from pathlib import Path

from sdk_tooling.adapters import git
from sdk_tooling.git_context import checkout_status, repository_environment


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
