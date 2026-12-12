"""Keep the independently installed Rust fixture aligned with producer inputs."""

import tomllib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class InstalledRustFixtureTests(unittest.TestCase):
    def test_public_consumer_url_matches_workspace_repository(self):
        workspace = tomllib.loads((ROOT / "Cargo.toml").read_text())["workspace"]
        checks = tomllib.loads((ROOT / "sdk-tooling.toml").read_text())["checks"]
        self.assertEqual(checks["rust_c"]["git_url"], workspace["package"]["repository"] + ".git")
