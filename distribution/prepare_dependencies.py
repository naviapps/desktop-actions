"""Prepare the locked native Swift dependencies from source."""

import argparse
import os
from pathlib import Path

from sdk_tooling.adapters import git
from sdk_tooling.artifacts import build_lock
from sdk_tooling.macos_cache import CACHE_DIRECTORY_ENV, local_cache
from sdk_tooling.macos_source import MacOSSourceCheckout
from sdk_tooling.manifest import macos_artifacts
from sdk_tooling.workspaces import temporary_workspace

from distribution.sources import (
    DESKTOP_APPLICATIONS,
    WINDOW_MANAGEMENT,
    fetch_revision,
    locked_revision,
    snapshot,
    source_url,
    verify_snapshot,
)


def prepare_native(checkout, name, revision, *, environment, cache=None):
    producer = MacOSSourceCheckout(checkout, environment=environment)
    available = (checkout / "Artifacts").is_dir()
    if not available and cache is not None:
        products = [(product.bundle, product.receipt) for product in macos_artifacts(checkout)]
        if cache.prepare(
            producer,
            name,
            revision,
            products,
            verify_source=lambda: verify_snapshot(checkout, revision) == revision,
        ):
            return
    if not available or not producer.verify(check=False):
        producer.prepare()


def prepare_dependency(root, name, *, cache=None):
    revision = locked_revision(root, name)
    dependency = root / ".deps" / name
    url = source_url(name)
    if dependency.is_symlink():
        raise ValueError(f"{name} must be an ordinary checkout")
    if dependency.exists():
        top = Path(os.fsdecode(git(dependency, "rev-parse", "--show-toplevel")).strip())
        if top != dependency:
            raise ValueError(f"Expected a checkout owned by {name} preparation")
        if verify_snapshot(dependency) != revision:
            fetch_revision(dependency, url, revision)
            git(dependency, "checkout", "--detach", "--no-overwrite-ignore", revision)
    else:
        with temporary_workspace(dependency.parent, prefix=name + "-") as workspace:
            candidate = workspace / name
            snapshot(url, revision, candidate)
            candidate.rename(dependency)
    verify_snapshot(dependency, revision)
    prepare_native(dependency, name, revision, environment=os.environ.copy(), cache=cache)
    verify_snapshot(dependency, revision)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--shared-cache", action="store_true", help="Enable the explicit local cache"
    )
    args = parser.parse_args()
    directory = os.environ.get(CACHE_DIRECTORY_ENV) if args.shared_cache else None
    cache = local_cache(directory) if directory else None
    root = Path(__file__).resolve().parents[1]
    with build_lock(root / ".deps"):
        for name in (DESKTOP_APPLICATIONS, WINDOW_MANAGEMENT):
            prepare_dependency(root, name, cache=cache)


if __name__ == "__main__":
    main()
