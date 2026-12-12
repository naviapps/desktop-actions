#!/usr/bin/env python3
"""Pack the verified native runtimes without publishing."""

import argparse
from pathlib import Path

from sdk_tooling import distribution
from sdk_tooling.adapters import load
from sdk_tooling.windows_delivery import RID
from sdk_tooling.workspaces import temporary_workspace

from distribution.verify_macos import MACOS_RUNTIMES, pack_pair

RUNTIMES = (*MACOS_RUNTIMES, RID)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--runtime", choices=RUNTIMES, action="append", required=True)
    parser.add_argument(
        "--window-management-source", type=Path, help="Local repository, mirror or Git bundle"
    )
    parser.add_argument(
        "--result",
        type=Path,
        required=True,
        help="Write the combined primary and dependency package filenames to a new file",
    )
    options = parser.parse_args(argv)
    if tuple(sorted(options.runtime)) != RUNTIMES:
        parser.error("Select each of the three runtimes exactly once")
    try:
        result = distribution.validate_nuget_request(options.runtime, options.result)
    except ValueError as error:
        parser.error(str(error))

    root = Path(__file__).resolve().parents[1]
    with temporary_workspace(None, prefix="desktop-actions-nuget-") as work:
        package, dependency, _ = pack_pair(
            root, options.runtime, work, dependency_source=options.window_management_source
        )
        (retained,) = load("nuget").publish_package_set(
            (dependency,), package.parent, runtimes=options.runtime
        )
        distribution.write_nuget_results((package, retained), options.result, result)


if __name__ == "__main__":
    main()
