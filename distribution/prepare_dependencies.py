"""Prepare the locked native Swift dependencies from source."""

import os
import subprocess
from pathlib import Path

from sdk_tooling.adapters import git
from sdk_tooling.artifacts import build_lock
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


def prepare_native(checkout, *, environment):
    environment = environment | {"MISE_TRUSTED_CONFIG_PATHS": str(checkout)}
    subprocess.run(["cargo", "fetch", "--locked"], cwd=checkout, env=environment, check=True)
    subprocess.run(
        ["mise", "run", "sdk-tooling", "--", "xcframework", "--ensure"],
        cwd=checkout,
        env=environment,
        check=True,
    )


def prepare_dependency(root, name):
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
    prepare_native(dependency, environment=os.environ.copy())
    verify_snapshot(dependency, revision)


def main():
    root = Path(__file__).resolve().parents[1]
    with build_lock(root / ".deps"):
        for name in (DESKTOP_APPLICATIONS, WINDOW_MANAGEMENT):
            prepare_dependency(root, name)


if __name__ == "__main__":
    main()
