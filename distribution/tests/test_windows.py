"""Windows x64 locked sources and desktop fixture delivery."""

import hashlib
import json
import os
import struct
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from sdk_tooling import windows_rust_acceptance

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
        with patch.object(windows_sdk, "locked_git_checkouts") as cargo_checkouts:
            revision = windows_sdk.verify_window_management_source(self.root, environment)
        cargo_checkouts.assert_not_called()
        self.assertEqual(revision, self.revision)
        checkout = self.root / "detached"
        sources.snapshot(self.mirror, revision, checkout)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        self.assertEqual(self.contract.read_text(encoding="utf-8"), "uncommitted local edit")
        (checkout / "Cargo.toml").write_text("altered", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "differs from its accepted revision"):
            sources.verify_snapshot(checkout, revision)

    def test_job_accepts_a_verified_one_commit_pack(self):
        environment = self.capture_source("pack")
        revision = windows_sdk.verify_window_management_source(self.root, environment)
        self.assertEqual(revision, self.revision)
        self.assertEqual(self.git(self.mirror, "rev-list", "HEAD"), self.revision)
        checkout = self.root / "detached pack"
        sources.snapshot(self.mirror, revision, checkout)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        self.assertEqual(self.git(checkout, "rev-list", "HEAD"), self.revision)

        self.payload.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "source or mirror differs"):
            windows_sdk.verify_window_management_source(self.root, environment)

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
                    windows_sdk.verify_window_management_source(self.root, environment)

    def test_bundle_bytes_must_match_capture(self):
        environment = self.capture_source()
        self.payload.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "source or mirror differs"):
            windows_sdk.verify_window_management_source(self.root, environment)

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
        sources.snapshot(os.path.relpath(self.source), self.revision, checkout)
        self.assertEqual(self.git(checkout, "rev-list", "HEAD"), self.revision)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        self.assertEqual(self.git(self.source, "rev-parse", "HEAD"), replacement)
        self.assertEqual(self.contract.read_text(encoding="utf-8"), "replacement")

    def test_captured_head_must_match_cargo_revision(self):
        environment = self.capture_source()
        self.git(self.mirror, "update-ref", "HEAD", self.newer_revision)
        with self.assertRaisesRegex(ValueError, "source or mirror differs"):
            windows_sdk.verify_window_management_source(self.root, environment)

    def test_lock_cannot_be_replaced_by_workspace_or_mismatched_source(self):
        environment = self.capture_source()
        for bad in (
            None,
            f"git+{sources.source_url(sources.WINDOW_MANAGEMENT)}?rev={self.revision}#{self.newer_revision}",
        ):
            self.write_lock(self.root, bad)
            with self.assertRaisesRegex(ValueError, "one immutable window-management"):
                windows_sdk.verify_window_management_source(self.root, environment)

    def test_local_source_is_verified_against_the_cargo_lock(self):
        self.prepare_source()
        with patch.object(windows_sdk, "locked_git_checkouts") as cargo_checkouts:
            revision = windows_sdk.verify_window_management_source(self.root, {})
        cargo_checkouts.assert_called_once_with(
            self.root,
            {
                "window-management": {
                    "git": sources.source_url("window-management"),
                    "rev": self.revision,
                }
            },
            target=windows_sdk.TARGET,
            environment={},
        )
        self.assertEqual(revision, self.revision)


class DesktopFixtureTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()

    def test_committed_fixture_uses_the_sdk_dependency_revisions(self):
        windows_sdk.verify_fixture_pins(windows_sdk.ROOT)

    def test_builds_and_stages_both_locked_x64_fixtures(self):
        with patch.object(windows_rust_acceptance.RustAcceptance, "__init__", return_value=None):
            acceptance = windows_rust_acceptance.RustAcceptance(self.root, {})
        executables = {
            "host": "desktop_acceptance.exe",
            "target-app": "test_owned_input_target.exe",
        }
        for machine in (0x8664, 0xAA64):
            with self.subTest(target_machine=hex(machine)), patch.object(acceptance, "run") as run:
                candidate = self.root / hex(machine)
                candidate.mkdir()
                commands = {name: [] for name in executables}

                def cargo(*command, cwd):
                    self.assertEqual(cwd, self.root)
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
                        self.assertIn("--release", arguments)
                        self.assertEqual(
                            arguments[arguments.index("--bin") + 1] + ".exe", executables[project]
                        )
                        target = Path(arguments[arguments.index("--target-dir") + 1])
                        output = target / windows_sdk.TARGET / "release" / executables[project]
                        output.parent.mkdir(parents=True, exist_ok=True)
                        dos = bytearray(64)
                        dos[:2] = b"MZ"
                        struct.pack_into("<I", dos, 0x3C, len(dos))
                        platform = machine if project == "target-app" else 0x8664
                        output.write_bytes(dos + b"PE\0\0" + struct.pack("<H", platform))

                run.side_effect = cargo
                if machine == 0xAA64:
                    with self.assertRaisesRegex(ValueError, "target-native x64 PE image"):
                        windows_sdk.build_desktop_fixtures(self.root, candidate, acceptance)
                else:
                    host, target = windows_sdk.build_desktop_fixtures(
                        self.root, candidate, acceptance
                    )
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

    def test_hosted_output_matches_the_distribution_upload_path(self):
        self.assertEqual(
            windows_rust_acceptance.acceptance_output(
                self.root, {"RUNNER_TEMP": str(self.root), "VM_RUNNER_ARTIFACTS_DIR": "/elsewhere"}
            ),
            self.root / "sdk-acceptance",
        )
        with self.assertRaisesRegex(ValueError, "absolute runner temporary directory"):
            windows_rust_acceptance.acceptance_output(self.root, {"RUNNER_TEMP": "relative"})

    def test_rust_acceptance_attests_x64_executables_and_rechecks_original_inputs(self):
        commit = "1" * 40
        dependency = "2" * 40
        fingerprint = "3" * 64
        support = {"sdk-tooling.toml": "4" * 64}
        output = self.root / "evidence"
        environment = {
            "VM_RUNNER_ARTIFACTS_DIR": str(output),
            "GITHUB_RUN_ID": "42",
            "GITHUB_RUN_ATTEMPT": "2",
            "CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER": "unselected-runner",
        }
        fixtures = ("desktop_acceptance.exe", "test_owned_input_target.exe")
        fixture_hashes = {
            filename: hashlib.sha256(filename.encode()).hexdigest() for filename in fixtures
        }
        staged = []
        attempts = []
        cargo_checks = []
        desktop_report = b'{"status":"passed"}'

        def checkout(source, revision, clone):
            self.assertEqual(source, self.root)
            self.assertEqual(revision, commit)
            clone.mkdir()

        def build_fixtures(root, candidate, _acceptance):
            self.assertEqual(root.name, "actions")
            self.assertEqual(candidate.parent, root.parent)
            self.assertFalse(any(candidate.iterdir()))
            staged.append(candidate)
            for fixture in fixtures:
                (candidate / fixture).write_bytes(fixture.encode())
            return tuple(candidate / fixture for fixture in fixtures)

        def output_directory(*, dir, prefix):
            self.assertEqual(dir, output)
            self.assertEqual(prefix, "desktop-actions-windows-")
            attempt = dir / f"{prefix}{len(attempts)}"
            attempt.mkdir()
            attempts.append(attempt)
            return str(attempt)

        def run(command, *, cwd, env, check, **_):
            self.assertTrue(check)
            self.assertEqual(env["PATH"], "msvc")
            self.assertEqual(env["CARGO_INCREMENTAL"], "0")
            self.assertEqual(env["RUSTUP_AUTO_INSTALL"], "0")
            self.assertNotIn("CARGO_TARGET_X86_64_PC_WINDOWS_MSVC_RUNNER", env)
            program, operation, *arguments = command
            if program == "cargo":
                self.assertEqual(cwd.name, "actions")
                self.assertIn("--locked", arguments)
                self.assertEqual(arguments[arguments.index("--target") + 1], windows_sdk.TARGET)
                if operation in ("clippy", "test"):
                    self.assertIn("--workspace", arguments)
                    self.assertIn("--offline", arguments)
                if operation == "clippy":
                    self.assertIn("--all-targets", arguments)
                cargo_checks.append(operation)
            else:
                self.assertEqual(Path(program), staged[-1] / fixtures[0])
                self.assertEqual(cwd, staged[-1])
                self.assertEqual(Path(operation), attempts[-1] / "desktop")
                Path(operation).mkdir()
                (Path(operation) / "result.json").write_bytes(desktop_report)

        with (
            patch.object(
                windows_rust_acceptance, "acceptance_source", return_value=(commit, fingerprint)
            ) as identity,
            patch.object(windows_sdk, "snapshot", side_effect=checkout),
            patch.object(windows_sdk, "verify_snapshot", return_value=commit),
            patch.object(
                windows_rust_acceptance,
                "support_inputs",
                side_effect=[support, support, support, support, support, {"input": "changed"}],
            ),
            patch.object(windows_sdk, "verify_fixture_pins"),
            patch.object(
                windows_sdk, "verify_window_management_source", return_value=dependency
            ) as verify_dependency,
            patch.object(
                windows_rust_acceptance.windows, "host_architecture", return_value="arm64"
            ),
            patch.object(
                windows_rust_acceptance.platform, "platform", return_value="Windows-fixture"
            ),
            patch.object(
                windows_rust_acceptance.windows,
                "native_msvc_environment",
                side_effect=lambda *_args, **_kwargs: (dict(environment, PATH="msvc"), None),
            ) as msvc,
            patch.object(subprocess, "run", side_effect=run),
            patch.object(windows_sdk, "build_desktop_fixtures", side_effect=build_fixtures),
            patch.object(windows_rust_acceptance, "mkdtemp", side_effect=output_directory),
        ):
            windows_sdk.accept(self.root, environment)
            windows_sdk.accept(self.root, environment, desktop=True)
            with self.assertRaisesRegex(ValueError, "sources or tools changed"):
                windows_sdk.accept(self.root, environment)

        identity.assert_any_call(
            self.root, match_actions=True, environment=environment, require_fingerprint=False
        )
        msvc.assert_any_call("arm64", environment, target_architecture="x64")
        self.assertEqual(verify_dependency.call_count, 3)
        self.assertEqual(cargo_checks, ["fetch", "clippy", "test"] * 3)
        self.assertEqual(len(attempts), 3)
        self.assertTrue(all(not candidate.exists() for candidate in staged))
        receipt_paths = [attempt / windows_sdk.ACCEPTANCE_RECEIPT for attempt in attempts]
        self.assertFalse(receipt_paths[2].exists())
        for receipt_path in receipt_paths[:2]:
            receipt = json.loads(receipt_path.read_bytes())
            self.assertEqual(receipt["source"], commit)
            self.assertEqual(receipt["workspaceFingerprint"], fingerprint)
            self.assertEqual(receipt["windowManagementSource"], dependency)
            self.assertEqual(receipt["target"], windows_sdk.TARGET)
            self.assertEqual(receipt["runtime"], "win-x64")
            self.assertEqual(receipt["hostArchitecture"], "arm64")
            self.assertEqual(receipt["supportInputs"], support)
            self.assertEqual(receipt["run"], "42")
            self.assertEqual(receipt["attempt"], "2")
            self.assertEqual(receipt["os"], "Windows-fixture")
            self.assertEqual(receipt["desktopExecutables"], fixture_hashes)
            self.assertFalse(any(receipt_path.parent.glob("*.exe")))
            self.assertFalse((receipt_path.parent / "sdk-windows").exists())
            self.assertNotIn("dllSha256", receipt)
            self.assertNotIn("exports", receipt)
        self.assertNotIn("desktopReportSha256", json.loads(receipt_paths[0].read_bytes()))
        self.assertEqual(
            json.loads(receipt_paths[1].read_bytes())["desktopReportSha256"],
            hashlib.sha256(desktop_report).hexdigest(),
        )


if __name__ == "__main__":
    unittest.main()
