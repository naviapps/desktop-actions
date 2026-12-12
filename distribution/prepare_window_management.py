"""Prepare the locked WindowManagement Swift dependency from source."""

import os
import subprocess
from pathlib import Path

from sdk_tooling.adapters import git
from sdk_tooling.artifacts import build_lock
from sdk_tooling.workspaces import temporary_workspace

from distribution.nuget import (
    WINDOW_MANAGEMENT_URL,
    locked_window_management_revision,
    snapshot,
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


def main():
    root = Path(__file__).resolve().parents[1]
    revision = locked_window_management_revision(root)
    dependency = root / ".deps/window-management"
    with build_lock(dependency.parent):
        if dependency.is_symlink():
            raise ValueError("WindowManagement must be an ordinary checkout")
        if dependency.exists():
            top = Path(os.fsdecode(git(dependency, "rev-parse", "--show-toplevel")).strip())
            if top != dependency:
                raise ValueError("Expected a checkout owned by the WindowManagement preparation")
            if verify_snapshot(dependency) != revision:
                git(dependency, "fetch", "--no-tags", WINDOW_MANAGEMENT_URL, revision)
                git(dependency, "checkout", "--detach", "--no-overwrite-ignore", revision)
        else:
            with temporary_workspace(dependency.parent, prefix="window-management-") as workspace:
                candidate = workspace / dependency.name
                snapshot(WINDOW_MANAGEMENT_URL, revision, candidate)
                candidate.rename(dependency)
        verify_snapshot(dependency, revision)
        prepare_native(dependency, environment=os.environ.copy())
        verify_snapshot(dependency, revision)


if __name__ == "__main__":
    main()
