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
        self.commit("ancestor")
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

    def capture_source(self, kind="bundle"):
        self.prepare_source()
        self.payload = self.root / f"0.{kind}"
        self.mirror = self.payload.with_suffix(".git")
        if kind == "pack":
            self.git(self.root, "init", "-q", "--bare", str(self.mirror))
            self.git(
                self.mirror,
                "-c",
                "fetch.unpackLimit=1",
                "fetch",
                "-q",
                "--depth=1",
                "--no-tags",
                self.source.as_uri(),
                f"{self.revision}:refs/heads/ci-source",
            )
            self.git(self.mirror, "symbolic-ref", "HEAD", "refs/heads/ci-source")
            (pack,) = (self.mirror / "objects" / "pack").glob("*.pack")
            self.payload.write_bytes(pack.read_bytes())
        else:
            self.git(self.source, "bundle", "create", str(self.payload), "HEAD", "--all")
            self.git(self.source, "clone", "-q", "--mirror", str(self.payload), str(self.mirror))
        entry = {
            "repository": f"naviapps/{sources.WINDOW_MANAGEMENT}",
            "url": sources.source_url(sources.WINDOW_MANAGEMENT),
            "revision": self.revision,
            kind: self.payload.name,
            "sha256": hashlib.sha256(self.payload.read_bytes()).hexdigest(),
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

    def test_job_accepts_a_verified_one_commit_pack(self):
        environment = self.capture_source("pack")
        mirror, revision = windows_sdk.dependency_source(self.root, environment)
        self.assertEqual((mirror, revision), (self.mirror, self.revision))
        self.assertEqual(self.git(mirror, "rev-list", "HEAD"), self.revision)
        checkout = self.root / "detached pack"
        sources.snapshot(mirror, revision, checkout)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")

        self.payload.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "source or mirror differs"):
            windows_sdk.dependency_source(self.root, environment)

    def test_pack_record_requires_one_canonical_member(self):
        environment = self.capture_source("pack")
        manifest = Path(environment["VM_RUNNER_SOURCE_MANIFEST"])
        (entry,) = json.loads(manifest.read_bytes())
        for changes in (
            {"pack": "../0.pack"},
            {"pack": "1.pack"},
            {"pack": "0.bundle"},
            {"bundle": "0.bundle"},
            {"revision": self.newer_revision},
        ):
            with self.subTest(changes=changes):
                manifest.write_text(json.dumps([entry | changes]), encoding="utf-8")
                with self.assertRaisesRegex(ValueError, "source differs from the Cargo lock"):
                    windows_sdk.dependency_source(self.root, environment)

    def test_bundle_bytes_must_match_capture(self):
        environment = self.capture_source()
        self.payload.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "source or mirror differs"):
            windows_sdk.dependency_source(self.root, environment)

    def test_package_snapshot_accepts_a_bundle_and_checks_the_required_revision(self):
        self.capture_source()
        checkout = self.root / "bundle checkout"
        sources.snapshot(self.payload, self.revision, checkout)
        self.assertEqual(sources.verify_snapshot(checkout), self.revision)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        with self.assertRaisesRegex(ValueError, "differs from its immutable revision"):
            sources.snapshot(self.payload, "1" * 40, self.root / "missing revision")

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
        with self.assertRaisesRegex(ValueError, "source or mirror differs"):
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

                def cargo(*command):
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

                if machine == 0xAA64:
                    with self.assertRaisesRegex(ValueError, "target-native x64 PE image"):
                        windows_sdk.build_desktop_fixtures(self.root, candidate, cargo)
                else:
                    host, target = windows_sdk.build_desktop_fixtures(self.root, candidate, cargo)
                    self.assertEqual((host.name, target.name), tuple(executables.values()))
                    self.assertEqual(host.parent, target.parent)
                    self.assertTrue(host.parent.is_relative_to(candidate))
                    self.assertTrue(host.is_file() and target.is_file())
                self.assertEqual(commands, {name: ["fetch", "build"] for name in executables})

    def test_runs_desktop_with_a_new_absolute_output_path_and_checks_report(self):
        executable = self.root / "desktop_acceptance.exe"
        output_parent = self.root / "artifacts"
        output_parent.mkdir()
        for status in ("passed", "failed"):
            with self.subTest(report_status=status):
                evidence = output_parent / status
                evidence.mkdir()

                def run(program, output, *, cwd):
                    self.assertEqual(program, executable)
                    self.assertTrue(output.is_absolute() and output.is_relative_to(output_parent))
                    self.assertFalse(output.exists())
                    self.assertEqual(cwd, executable.parent)
                    output.mkdir()
                    (output / "result.json").write_text(
                        json.dumps({"status": status}), encoding="utf-8"
                    )

                if status == "passed":
                    receipt = windows_sdk.run_desktop(executable, evidence, run)
                    self.assertEqual(json.loads(receipt.read_bytes()), {"status": "passed"})
                else:
                    with self.assertRaisesRegex(ValueError, "desktop acceptance did not pass"):
                        windows_sdk.run_desktop(executable, evidence, run)

    def test_hosted_acceptance_rejects_explicit_desktop_execution(self):
        with (
            patch.object(windows_sdk, "verify_snapshot") as snapshot,
            self.assertRaisesRegex(ValueError, "require an owned interactive Windows desktop"),
        ):
            windows_sdk.accept(self.root, {"GITHUB_ACTIONS": "true"}, desktop=True)
        snapshot.assert_not_called()

    def test_shared_acceptance_exports_each_run_and_rechecks_original_inputs(self):
        commit = "1" * 40
        dependency = "2" * 40
        output = self.root / "evidence"
        environment = {
            "CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER": "inherited",
            "VM_RUNNER_ARTIFACTS_DIR": str(output),
        }
        fixtures = ("desktop_acceptance.exe", "test_owned_input_target.exe")
        published = []

        def checkout(_source, revision, clone):
            self.assertEqual(revision, commit)
            clone.mkdir()
            (clone / "sdk-tooling.toml").write_text(
                '[checks.bindings]\nabi_fixture = "fixture.c"\n', encoding="utf-8"
            )

        def build_fixtures(_root, candidate, _run):
            for fixture in fixtures:
                (candidate / fixture).write_bytes(fixture.encode())
            return tuple(candidate / fixture for fixture in fixtures)

        def shared_accept(clone, **settings):
            self.assertEqual(settings["c_fixture"], "fixture.c")
            self.assertEqual(settings["c_flags"], ("/MT",))
            self.assertEqual(settings["environment"], environment)
            selected = settings["configure_environment"](dict(environment, PATH="msvc"))
            attempt = Path(selected.pop("VM_RUNNER_ARTIFACTS_DIR"))
            self.assertEqual(attempt.parent, output)
            self.assertFalse(any(attempt.iterdir()))
            self.assertEqual(selected, {"CARGO_INCREMENTAL": "0", "PATH": "msvc"})
            settings["validate_dependencies"](selected)
            extra = settings["sdk_fixture"](clone, None)
            self.assertEqual(extra["windowManagementSource"], dependency)
            self.assertEqual(set(extra["desktopExecutables"]), set(fixtures))
            self.assertEqual(settings["receipt_name"], "desktop-actions-windows.json")
            published.append(attempt)
            return "arm64"

        with (
            patch.object(windows_sdk, "snapshot", side_effect=checkout),
            patch.object(windows_sdk, "verify_snapshot", return_value=commit),
            patch.object(
                windows_sdk,
                "support_inputs",
                side_effect=[{}, {}, {}, {}, {}, {"fixture": "changed"}],
            ),
            patch.object(windows_sdk, "verify_fixture_pins"),
            patch.object(windows_sdk, "dependency_source", return_value=(self.root, dependency)),
            patch.object(windows_sdk, "git", return_value=dependency.encode()),
            patch.object(windows_sdk, "build_desktop_fixtures", side_effect=build_fixtures),
            patch.object(windows_sdk, "accept_x64", side_effect=shared_accept),
        ):
            windows_sdk.accept(self.root, environment)
            windows_sdk.accept(self.root, environment)
            with self.assertRaisesRegex(ValueError, "sources or tools changed"):
                windows_sdk.accept(self.root, environment)
        self.assertEqual(len(published), 2)
        self.assertNotEqual(*published)


if __name__ == "__main__":
    unittest.main()
