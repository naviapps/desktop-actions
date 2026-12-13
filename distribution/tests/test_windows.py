"""Windows x64 locked sources and desktop fixture delivery."""

import hashlib
import json
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from distribution import sources
from distribution import verify_windows as windows_sdk


class LockedDependencyTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()

    def prepare_source(self):
        self.source = self.root / "source"
        self.source.mkdir()
        self.git(self.source, "init", "-q")
        self.contract = self.source / "Cargo.toml"
        self.commit("first")
        self.revision = self.git(self.source, "rev-parse", "HEAD")
        self.commit("newer")
        self.newer_revision = self.git(self.source, "rev-parse", "HEAD")
        self.git(self.source, "checkout", "-q", "--detach", self.revision)
        self.source_uri = f"git+{sources.source_url(sources.WINDOW_MANAGEMENT)}?rev={self.revision}#{self.revision}"
        self.write_lock(self.root, self.source_uri)
        self.metadata = {
            "packages": [
                {
                    "name": "window-management",
                    "manifest_path": str(self.source / "crates/core/Cargo.toml"),
                    "source": self.source_uri,
                }
            ],
        }

    @staticmethod
    def write_lock(root, source):
        text = '[[package]]\nname = "window-management"\n'
        if source is not None:
            text += f'source = "{source}"\n'
        (root / "Cargo.lock").write_text(text, encoding="utf-8")

    def capture_source(self):
        self.prepare_source()
        self.bundle = self.root / "0.bundle"
        self.git(self.source, "bundle", "create", str(self.bundle), "HEAD", "--all")
        self.mirror = self.bundle.with_suffix(".git")
        self.git(self.source, "clone", "-q", "--mirror", str(self.bundle), str(self.mirror))
        entry = {
            "repository": f"naviapps/{sources.WINDOW_MANAGEMENT}",
            "url": sources.source_url(sources.WINDOW_MANAGEMENT),
            "revision": self.revision,
            "bundle": self.bundle.name,
            "sha256": hashlib.sha256(self.bundle.read_bytes()).hexdigest(),
        }
        manifest = self.root / "manifest.json"
        manifest.write_text(json.dumps([entry]), encoding="utf-8")
        return {"VM_RUNNER_SOURCE_MANIFEST": str(manifest)}

    @staticmethod
    def git(root, *arguments):
        return subprocess.check_output(
            [
                "git",
                "-C",
                str(root),
                "-c",
                "commit.gpgsign=false",
                "-c",
                "user.name=Fixture",
                "-c",
                "user.email=fixture@example.invalid",
                *arguments,
            ],
            text=True,
        ).strip()

    def commit(self, content):
        self.contract.write_text(content, encoding="utf-8")
        self.git(self.source, "add", "Cargo.toml")
        self.git(self.source, "commit", "-qm", content)

    def test_job_build_does_not_use_the_working_copy_or_newer_ref(self):
        environment = self.capture_source()
        self.contract.write_text("uncommitted local edit", encoding="utf-8")
        with patch.object(
            windows_sdk.subprocess, "check_output", wraps=subprocess.check_output
        ) as commands:
            mirror, revision = windows_sdk.dependency_source(self.root, environment)
        self.assertFalse(any(command.args[0][0] == "cargo" for command in commands.call_args_list))
        self.assertEqual((mirror, revision), (self.mirror, self.revision))
        checkout = self.root / "detached"
        sources.snapshot(mirror, revision, checkout)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        self.assertEqual(self.contract.read_text(encoding="utf-8"), "uncommitted local edit")
        (checkout / "Cargo.toml").write_text("altered", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "differs from its accepted revision"):
            sources.verify_snapshot(checkout, revision)

    def test_bundle_bytes_must_match_capture(self):
        environment = self.capture_source()
        self.bundle.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "bundle or mirror differs"):
            windows_sdk.dependency_source(self.root, environment)

    def test_package_snapshot_accepts_a_bundle_and_checks_the_required_revision(self):
        self.capture_source()
        checkout = self.root / "bundle checkout"
        sources.snapshot(self.bundle, self.revision, checkout)
        self.assertEqual(sources.verify_snapshot(checkout), self.revision)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        with self.assertRaisesRegex(ValueError, "differs from its immutable revision"):
            sources.snapshot(self.bundle, "1" * 40, self.root / "missing revision")

    def test_local_repository_snapshot_uses_the_exact_pin_outside_visible_refs(self):
        self.prepare_source()
        self.git(self.source, "switch", "--orphan", "replacement")
        self.commit("replacement")
        replacement = self.git(self.source, "rev-parse", "HEAD")
        for reference in self.git(
            self.source, "for-each-ref", "--format=%(refname)", "refs/heads"
        ).splitlines():
            if reference != "refs/heads/replacement":
                self.git(self.source, "update-ref", "-d", reference)
        self.assertEqual(self.git(self.source, "rev-parse", self.revision), self.revision)

        checkout = self.root / "exact historical checkout"
        sources.snapshot(self.source, self.revision, checkout)
        self.assertEqual(self.git(checkout, "rev-parse", "HEAD"), self.revision)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        self.assertEqual(self.git(self.source, "rev-parse", "HEAD"), replacement)
        self.assertEqual(self.contract.read_text(encoding="utf-8"), "replacement")

    def test_captured_head_must_match_cargo_revision(self):
        environment = self.capture_source()
        self.git(self.mirror, "update-ref", "HEAD", self.newer_revision)
        with self.assertRaisesRegex(ValueError, "bundle or mirror differs"):
            windows_sdk.dependency_source(self.root, environment)

    def test_lock_cannot_be_replaced_by_workspace_or_mismatched_source(self):
        environment = self.capture_source()
        for bad in (
            None,
            f"git+{sources.source_url(sources.WINDOW_MANAGEMENT)}?rev={self.revision}#{self.newer_revision}",
        ):
            self.write_lock(self.root, bad)
            with self.assertRaisesRegex(ValueError, "one immutable window-management"):
                windows_sdk.dependency_source(self.root, environment)

    def test_local_source_path_must_still_resolve_to_the_locked_commit(self):
        self.prepare_source()
        with patch.object(
            windows_sdk.subprocess, "check_output", return_value=json.dumps(self.metadata).encode()
        ) as metadata:
            source, revision = windows_sdk.dependency_source(self.root, {})
        metadata.assert_called_once_with(
            [
                "cargo",
                "metadata",
                "--locked",
                "--offline",
                "--format-version",
                "1",
                "--filter-platform",
                windows_sdk.TARGET,
            ],
            cwd=self.root,
            env={},
        )
        self.assertEqual(source, self.source)
        self.assertEqual(revision, self.revision)
        with self.assertRaisesRegex(ValueError, "differs from its immutable revision"):
            sources.snapshot(source, "1" * 40, self.root / "invalid")


class DesktopFixtureTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()

    def test_builds_and_stages_both_locked_x64_fixtures(self):
        executables = {
            "host": "desktop_acceptance.exe",
            "target-app": "test_owned_input_target.exe",
        }
        for machine in (0x8664, 0xAA64):
            with self.subTest(target_machine=hex(machine)):
                candidate = self.root / hex(machine)
                candidate.mkdir()
                commands = {name: [] for name in executables}

                def cargo(command, **_):
                    arguments = list(map(str, command))
                    tool, operation = arguments[:2]
                    self.assertEqual(tool, "cargo")
                    self.assertIn("--locked", arguments)
                    self.assertEqual(arguments[arguments.index("--target") + 1], windows_sdk.TARGET)
                    manifest = Path(arguments[arguments.index("--manifest-path") + 1])
                    self.assertEqual(
                        manifest.parent.parent, self.root / "fixtures/acceptance/windows"
                    )
                    project = manifest.parent.name
                    commands[project].append(operation)
                    if operation == "build":
                        self.assertIn("--offline", arguments)
                        target = Path(arguments[arguments.index("--target-dir") + 1])
                        profile = "release" if "--release" in arguments else "debug"
                        output = target / windows_sdk.TARGET / profile / executables[project]
                        output.parent.mkdir(parents=True, exist_ok=True)
                        dos = bytearray(64)
                        dos[:2] = b"MZ"
                        struct.pack_into("<I", dos, 0x3C, len(dos))
                        platform = machine if project == "target-app" else 0x8664
                        output.write_bytes(dos + b"PE\0\0" + struct.pack("<H", platform))

                with patch.object(windows_sdk.subprocess, "run", side_effect=cargo):
                    if machine == 0xAA64:
                        with self.assertRaisesRegex(ValueError, "target-native x64 PE image"):
                            windows_sdk.build_desktop_fixtures(self.root, {}, candidate)
                    else:
                        host, target = windows_sdk.build_desktop_fixtures(self.root, {}, candidate)
                        self.assertEqual((host.name, target.name), tuple(executables.values()))
                        self.assertEqual(host.parent, target.parent)
                        self.assertTrue(host.parent.is_relative_to(candidate))
                        self.assertTrue(host.is_file() and target.is_file())
                self.assertEqual(commands, {name: ["fetch", "build"] for name in executables})

    def test_runs_desktop_with_a_new_absolute_output_path_and_checks_report(self):
        executable = self.root / "desktop_acceptance.exe"
        output_parent = self.root / "artifacts"
        output_parent.mkdir()
        environment = {"VM_RUNNER_ARTIFACTS_DIR": str(output_parent)}

        for status in ("passed", "failed"):
            with self.subTest(report_status=status):

                def run(command, *, cwd, env, check, **_):
                    self.assertEqual(len(command), 2)
                    self.assertEqual(Path(command[0]), executable)
                    output = Path(command[1])
                    self.assertTrue(output.is_absolute() and output.is_relative_to(output_parent))
                    self.assertFalse(output.exists())
                    self.assertEqual(cwd, executable.parent)
                    self.assertEqual(env, environment)
                    self.assertTrue(check)
                    output.mkdir()
                    (output / "result.json").write_text(
                        json.dumps({"status": status}), encoding="utf-8"
                    )

                with patch.object(windows_sdk.subprocess, "run", side_effect=run) as execute:
                    if status == "passed":
                        receipt = windows_sdk.run_desktop(
                            executable, output_parent, env=environment
                        )
                        self.assertEqual(
                            receipt, Path(execute.call_args.args[0][1]) / "result.json"
                        )
                    else:
                        with self.assertRaisesRegex(ValueError, "desktop acceptance did not pass"):
                            windows_sdk.run_desktop(executable, output_parent, env=environment)
                execute.assert_called_once()

    def test_hosted_acceptance_rejects_explicit_desktop_execution(self):
        with (
            patch.object(windows_sdk, "verify_snapshot") as snapshot,
            self.assertRaisesRegex(ValueError, "require an owned interactive Windows desktop"),
        ):
            windows_sdk.accept(
                self.root, {"GITHUB_ACTIONS": "true"}, "x64", self.root, desktop=True
            )
        snapshot.assert_not_called()


if __name__ == "__main__":
    unittest.main()
