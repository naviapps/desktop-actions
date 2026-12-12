"""Windows x64 packaging inputs and native fixture selection."""

import hashlib
import json
import subprocess
import tempfile
import unittest
from contextlib import redirect_stderr
from io import StringIO
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, call, patch

from sdk_tooling.adapters import load

from distribution import nuget, pack_nuget, verify_macos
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
        self.source_uri = f"git+{nuget.WINDOW_MANAGEMENT_URL}?rev={self.revision}#{self.revision}"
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
            "repository": nuget.WINDOW_MANAGEMENT,
            "url": nuget.WINDOW_MANAGEMENT_URL,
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
        nuget.snapshot(mirror, revision, checkout)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        self.assertEqual(self.contract.read_text(encoding="utf-8"), "uncommitted local edit")
        (checkout / "Cargo.toml").write_text("altered", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "differs from its accepted revision"):
            nuget.verify_snapshot(checkout, revision)

    def test_combined_pack_rejects_invalid_result_before_packing(self):
        existing = self.root / "result.txt"
        existing.write_text("preserve", encoding="utf-8")
        runtimes = [arg for runtime in pack_nuget.RUNTIMES for arg in ("--runtime", runtime)]
        for path in (existing, self.root / "missing" / "result.txt"):
            with (
                self.subTest(path=path),
                patch.object(pack_nuget, "pack_pair", side_effect=AssertionError("packing began")),
                redirect_stderr(StringIO()) as message,
            ):
                with self.assertRaises(SystemExit) as error:
                    pack_nuget.main([*runtimes, "--result", str(path)])
                self.assertEqual(error.exception.code, 2)
                self.assertIn("result path must name a new file", message.getvalue())
        self.assertEqual(existing.read_text(encoding="utf-8"), "preserve")

    def test_macos_feed_retains_verified_pairs_without_replacing_existing_packages(self):
        destination = self.root / verify_macos.MACOS_FEED
        combined = destination.parent / "packages" / "actions.nupkg"
        combined.parent.mkdir(parents=True)
        combined.write_bytes(b"combined")
        package = self.root / "actions.nupkg"
        dependency = self.root / "windows.nupkg"
        for candidate in (package, dependency):
            candidate.write_bytes(candidate.name.encode())
            candidate.with_suffix(".nupkg.json").write_text(
                json.dumps(
                    {
                        "package": candidate.name,
                        "runtimes": verify_macos.MACOS_RUNTIMES,
                        "sha256": hashlib.sha256(candidate.read_bytes()).hexdigest(),
                    }
                ),
                encoding="utf-8",
            )
        dependency.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "package differs from its accepted receipt"):
            verify_macos.retain_macos_feed(destination, (package, dependency))
        self.assertFalse(destination.exists())

        dependency.write_bytes(dependency.name.encode())
        verify_macos.retain_macos_feed(destination, (package, dependency))
        with self.assertRaisesRegex(ValueError, "Move the existing macOS feed"):
            verify_macos.retain_macos_feed(destination, (package, dependency))
        self.assertEqual(combined.read_bytes(), b"combined")
        self.assertCountEqual(
            [path.name for path in destination.iterdir()],
            ["actions.nupkg", "actions.nupkg.json", "windows.nupkg", "windows.nupkg.json"],
        )

    def test_bundle_bytes_must_match_capture(self):
        environment = self.capture_source()
        self.bundle.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "bundle or mirror differs"):
            windows_sdk.dependency_source(self.root, environment)

    def test_package_snapshot_accepts_a_bundle_and_checks_the_required_revision(self):
        self.capture_source()
        checkout = self.root / "bundle checkout"
        nuget.snapshot(self.bundle, self.revision, checkout)
        self.assertEqual(nuget.verify_snapshot(checkout), self.revision)
        self.assertEqual((checkout / "Cargo.toml").read_text(encoding="utf-8"), "first")
        with self.assertRaisesRegex(ValueError, "differs from its immutable revision"):
            nuget.snapshot(self.bundle, "1" * 40, self.root / "missing revision")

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
        nuget.snapshot(self.source, self.revision, checkout)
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
            f"git+{nuget.WINDOW_MANAGEMENT_URL}?rev={self.revision}#{self.newer_revision}",
        ):
            self.write_lock(self.root, bad)
            with self.assertRaisesRegex(ValueError, "one immutable WindowManagement"):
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
            nuget.snapshot(source, "1" * 40, self.root / "invalid")

    def test_managed_package_version_is_bound_to_rust_dependency(self):
        declaration = self.root / "sdk-tooling.toml"
        declaration.write_text('[checks.nuget]\npackage_id = "Fixture.Actions"\n')
        project = self.root / "bindings/dotnet/src/Fixture.Actions/Fixture.Actions.csproj"
        project.parent.mkdir(parents=True)
        project.write_text(
            '<Project><ItemGroup><PackageReference Include="NaviApps.WindowManagement" '
            'Version="[0.1.0]" /></ItemGroup></Project>',
            encoding="utf-8",
        )
        checks = windows_sdk.read_section(self.root, "checks")
        package_id, _ = nuget.package_declaration(checks)
        self.assertEqual(nuget.managed_project(self.root, package_id), project)
        nuget.check_dependency_version(project, SimpleNamespace(version="0.1.0"))
        with self.assertRaisesRegex(ValueError, "version differs from the locked Rust SDK"):
            nuget.check_dependency_version(project, SimpleNamespace(version="0.2.0"))
        declaration.write_text('[checks.nuget]\npackage_id = "../Fixture.Actions"\n')
        with self.assertRaisesRegex(ValueError, "Declare the NuGet package ID"):
            nuget.package_declaration(windows_sdk.read_section(self.root, "checks"))

    def test_combined_pack_requires_both_locked_sources_and_accepted_native_aot(self):
        self.prepare_source()
        self.write_lock(self.source, self.source_uri)
        handoff = self.source / ".native-build/windows"
        handoff.mkdir(parents=True)
        receipt = {
            "schema": 1,
            "runtime": "win-x64",
            "source": self.revision,
            "windowManagementSource": self.revision,
            "nativeAotFixtureExecuted": True,
            "outputs": {},
        }
        for changed, value, message in (
            ("source", self.newer_revision, "locked SDK revisions"),
            ("windowManagementSource", self.newer_revision, "locked SDK revisions"),
            ("nativeAotFixtureExecuted", False, "successful Native AOT fixture"),
        ):
            with (
                self.subTest(changed=changed),
                tempfile.TemporaryDirectory() as work,
                patch.object(verify_macos, "ffi_product"),
                patch.object(
                    verify_macos,
                    "read_section",
                    return_value={"nuget": {"package_id": "Fixture.Actions"}},
                ),
                patch.object(verify_macos, "managed_project"),
                patch.object(verify_macos, "check_dependency_version"),
            ):
                load("artifacts").write_json(
                    handoff / nuget.WINDOWS_RECEIPT, receipt | {changed: value}
                )
                with self.assertRaisesRegex(ValueError, message):
                    verify_macos.pack_pair(
                        self.source,
                        (*verify_macos.MACOS_RUNTIMES, "win-x64"),
                        Path(work),
                        dependency_source=self.source,
                    )


class NativeFixtureTests(unittest.TestCase):
    def test_consumer_cannot_select_a_different_package_from_the_feed(self):
        with self.assertRaisesRegex(ValueError, "declared consumer package ID differs"):
            windows_sdk.check_installed_package(
                Mock(side_effect=AssertionError("consumer started")),
                "dotnet",
                {},
                SimpleNamespace(version="0.1.0"),
                "Fixture.Window",
                Path("Fixture.Actions.0.1.0.nupkg"),
                Path("Program.cs"),
                Path("Fixture.Window.0.1.0.nupkg"),
            )

    def test_windows_nuget_acceptance_uses_declared_fixture_paths_and_modes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            normal = root / "relocated/Program.cs"
            normal.parent.mkdir()
            normal.touch()
            reflection = normal.with_name("ReflectionFreeConsumer.cs")
            reflection.touch()
            manifest = root / "sdk-checks.toml"
            manifest.write_text(
                '[nuget]\npackage_id = "Fixture.Window"\nfixtures = ["relocated/Program.cs"]\n'
            )
            self.assertEqual(
                windows_sdk.nuget_fixtures(
                    normal.parent / "..", windows_sdk.read_section(root, "checks")["nuget"]
                ),
                [(normal, False)],
            )
            manifest.unlink()
            manifest = root / "sdk-tooling.toml"
            header = '[checks.nuget]\npackage_id = "Fixture.Actions"\n'
            manifest.write_text(header + 'fixtures = ["relocated/Program.cs"]\n')
            with self.assertRaisesRegex(ValueError, "ordinary and reflection-free"):
                windows_sdk.nuget_fixtures(
                    root,
                    windows_sdk.read_section(root, "checks")["nuget"],
                    require_reflection_free=True,
                )
            manifest.write_text(
                header + 'fixtures = ["relocated/ReflectionFreeConsumer.cs", '
                '"relocated/Program.cs"]\n'
            )
            self.assertEqual(
                windows_sdk.nuget_fixtures(
                    root,
                    windows_sdk.read_section(root, "checks")["nuget"],
                    require_reflection_free=True,
                ),
                [(reflection, True), (normal, False)],
            )

    def test_windows_binding_fixtures_follow_current_and_locked_dependency_manifests(self):
        for declaration, table in (
            ("sdk-tooling.toml", "checks.bindings"),
            ("sdk-checks.toml", "bindings"),
        ):
            with self.subTest(declaration=declaration), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary).resolve()
                (root / declaration).write_text(
                    f'[{table}]\nabi_fixture = "owned.c"\ndotnet_project = "Owned.csproj"\n',
                    encoding="utf-8",
                )
                c_source = root / "owned.c"
                project = root / "Owned.csproj"
                c_source.touch()
                project.touch()
                nested = root / "nested"
                nested.mkdir()
                native = SimpleNamespace(root=root, ffi=root / "ffi", library="binding")
                binding_checks = Mock()

                checks = windows_sdk.read_section(root, "checks")
                windows_sdk.check_c_fixture(
                    native, lambda _: binding_checks, root / "native", checks
                )

                binding_checks.check_c.assert_called_once_with(
                    source=c_source,
                    include_dirs=(native.ffi / "include",),
                    library=root / "native/binding.dll",
                    work_parent=root / ".native-build",
                    argv=["--windows-architecture", "x64"],
                )
                self.assertEqual(
                    windows_sdk.binding_fixture(nested / "..", checks, "dotnet_project"),
                    project,
                )

    def test_window_management_uses_its_own_pinned_build_and_acceptance_tools(self):
        actions = Mock()
        window = SimpleNamespace(root=None, version="0.1.0")
        actions_checks, window_checks = object(), object()
        actions_nuget, window_nuget = object(), object()
        selected = Mock()

        def window_product(root):
            window.root = root
            return window

        window_plan = Mock()
        window_plan.ffi_product.side_effect = window_product
        package_path = ".native-build/packages/NaviApps.WindowManagement.0.1.0.nupkg"
        window_packer = Mock()
        window_packer.pack_declared.side_effect = lambda root, *args, **kwargs: root / package_path
        window_selected = Mock(side_effect={"native_plan": window_plan, "nuget": window_packer}.get)
        binary = Mock()
        with (
            tempfile.TemporaryDirectory() as temporary,
            patch.object(windows_sdk, "git", return_value=b"source"),
            patch.object(windows_sdk, "verify_snapshot", return_value="source"),
            patch.object(windows_sdk, "snapshot"),
            patch.object(windows_sdk, "support_inputs", return_value={}),
            patch.object(windows_sdk.subprocess, "run") as run,
            patch.object(
                windows_sdk, "dependency_source", return_value=("mirror", "source")
            ) as dependency,
            patch.object(windows_sdk, "ffi_product", return_value=actions),
            patch.object(windows_sdk, "pinned_tooling", return_value=window_selected) as pin,
            patch.object(
                windows_sdk, "read_section", side_effect=[actions_checks, window_checks]
            ) as read,
            patch.object(
                windows_sdk,
                "package_declaration",
                side_effect=[("Fixture.Actions", actions_nuget), ("Fixture.Window", window_nuget)],
            ) as declaration,
            patch.object(windows_sdk, "managed_project") as project,
            patch.object(windows_sdk, "check_dependency_version"),
            patch.object(
                windows_sdk, "build_sdk", side_effect=[binary, OSError("stop at primary build")]
            ) as build,
            patch.object(windows_sdk, "check_c_fixture") as check_c,
            patch.object(
                windows_sdk,
                "nuget_fixtures",
                return_value=[(Path("declared/Program.cs"), False)],
            ) as fixtures,
            patch.object(windows_sdk, "check_installed_package") as check_package,
        ):
            with self.assertRaisesRegex(OSError, "stop at primary build"):
                windows_sdk.accept(Path(temporary), {}, "x64", "tools", "dotnet", selected, False)

        child = pin.call_args.args[0]
        parent = child.with_name("actions")
        fetches = run.call_args_list
        self.assertEqual([fetch.kwargs["cwd"] for fetch in fetches], [parent, child])
        self.assertEqual(
            [fetch.args[0] for fetch in fetches], [windows_sdk.locked_fetch_args()] * 2
        )
        dependency.assert_called_once_with(parent, fetches[0].kwargs["env"])
        self.assertEqual(window_selected.call_args_list, [call("native_plan"), call("nuget")])
        window_plan.ffi_product.assert_called_once_with(child)
        self.assertEqual(
            [item.args[:2] for item in build.call_args_list],
            [(window, window_selected), (actions, selected)],
        )
        self.assertEqual(read.call_args_list, [call(parent, "checks"), call(child, "checks")])
        self.assertEqual(declaration.call_args_list, [call(actions_checks), call(window_checks)])
        project.assert_called_once_with(parent, "Fixture.Actions")
        check_c.assert_called_once_with(window, window_selected, binary, window_checks)
        window_packer.pack_declared.assert_called_once_with(
            child, (windows_sdk.RID,), environment=fetches[1].kwargs["env"], native=window
        )
        fixtures.assert_called_once_with(child, window_nuget)
        self.assertEqual(check_package.call_args.args[0], window_selected)
        self.assertEqual(check_package.call_args.args[4], "Fixture.Window")
        self.assertEqual(check_package.call_args.args[5], child / package_path)
        self.assertEqual(check_package.call_args.args[-1], Path("declared/Program.cs"))

    def test_window_management_package_result_must_match_locked_version(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            native = SimpleNamespace(root=root, version="0.1.0")
            result = root / "result"
            command = ["pinned-tooling", "distribution", "pack-nuget"]
            env = {"DOTNET_BIN": "owned-dotnet"}
            expected = "NaviApps.WindowManagement.0.1.0.nupkg"
            with patch.object(nuget.subprocess, "run") as run:
                run.side_effect = lambda *args, **kwargs: result.write_text(
                    "NaviApps.WindowManagement.0.2.0.nupkg", encoding="utf-8"
                )
                with self.assertRaisesRegex(ValueError, "locked package filename"):
                    nuget.pack_window_management(native, command, ["osx-arm64"], result, env)
                run.assert_called_once_with(
                    [*command, "--runtime", "osx-arm64", "--result", str(result)],
                    cwd=root,
                    env=env,
                    check=True,
                )
                result.unlink()
                run.side_effect = lambda *args, **kwargs: result.write_text(
                    expected, encoding="utf-8"
                )
                self.assertEqual(
                    nuget.pack_window_management(native, command, ["osx-arm64"], result, env),
                    root / ".native-build/packages" / expected,
                )

    def test_disposable_windows_build_uses_platform_temp_without_incremental_compilation(self):
        environment = {"CARGO_INCREMENTAL": "1", "CARGO_NET_OFFLINE": "true"}
        selected = {
            "artifacts": Mock(),
            "windows": Mock(),
            "ffi": SimpleNamespace(FfiProduct=object),
            "cargo": Mock(),
        }.__getitem__
        with (
            tempfile.TemporaryDirectory() as temporary,
            patch.object(windows_sdk, "git", return_value=b"source"),
            patch.object(windows_sdk, "verify_snapshot", return_value="source"),
            patch.object(windows_sdk, "snapshot"),
            patch.object(windows_sdk, "support_inputs", return_value={}),
            patch.object(
                windows_sdk.subprocess, "run", side_effect=OSError("stop at fetch")
            ) as run,
        ):
            with self.assertRaisesRegex(OSError, "stop at fetch"):
                windows_sdk.accept(
                    Path(temporary),
                    environment,
                    "arm64",
                    "tools",
                    "dotnet",
                    selected,
                    False,
                )
        self.assertEqual(run.call_args.kwargs["env"]["CARGO_INCREMENTAL"], "0")
        self.assertEqual(run.call_args.kwargs["env"]["CARGO_NET_OFFLINE"], "true")
        self.assertEqual(environment["CARGO_INCREMENTAL"], "1")
        workspace = run.call_args.kwargs["cwd"].parent
        self.assertEqual(workspace.parent.resolve(), Path(tempfile.gettempdir()).resolve())
        self.assertFalse(workspace.exists())

    def test_desktop_build_stages_the_locked_x64_rust_target(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            native = SimpleNamespace(root=root, library="desktop_actions")
            dotnet = Mock()
            artifacts = Mock()
            windows = Mock()
            selected = {"dotnet": dotnet, "artifacts": artifacts, "windows": windows}.__getitem__
            with patch.object(windows_sdk.subprocess, "run") as run:
                windows_sdk.run_managed_fixture(
                    native,
                    selected,
                    "dotnet",
                    {},
                    root / "accepted",
                    (root / "feed",),
                    root / windows_sdk.DESKTOP,
                    root / "result",
                )
            properties = dotnet.build_managed.call_args.kwargs["properties"]
            self.assertEqual(properties["RuntimeIdentifier"], "win-x64")
            self.assertEqual(properties["UseAppHost"], "false")
            output = Path(properties["OutDir"])
            self.assertEqual(output.parent, root)
            self.assertFalse(output.exists())
            target = root / "target/x86_64-pc-windows-msvc/debug/test_owned_input_target.exe"
            windows.require_pe_machine.assert_called_once_with(target, "x64")
            self.assertEqual(
                artifacts.stage_native.call_args_list,
                [
                    call(root / "accepted/desktop_actions.dll", output / "desktop_actions.dll"),
                    call(target, output / target.name),
                ],
            )
            cargo = [
                "cargo",
                "build",
                "--locked",
                "--offline",
                "--target",
                "x86_64-pc-windows-msvc",
            ]
            cargo.extend(["--target-dir", root / "target", "--manifest-path"])
            cargo.append(root / "fixtures/acceptance/windows/target-app/Cargo.toml")
            self.assertEqual(run.call_args_list[0].args[0], cargo)
            self.assertEqual(
                run.call_args.args[0],
                [
                    "dotnet",
                    str(output / "DesktopActions.WindowsAcceptance.dll"),
                    str(root / "result"),
                ],
            )

    def test_managed_fixture_cleans_build_outputs_when_execution_fails(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary).resolve()
            native = SimpleNamespace(root=root, library="desktop_actions")
            project = root / "relocated/Custom.Tests.csproj"
            dotnet = Mock()
            artifacts = Mock()
            selected = {"dotnet": dotnet, "artifacts": artifacts}.__getitem__

            def fail(command, **_options):
                assembly = Path(command[1])
                assembly.touch()
                raise OSError("execution failed")

            with (
                patch.object(windows_sdk.subprocess, "run", side_effect=fail) as run,
                self.assertRaisesRegex(OSError, "execution failed"),
            ):
                windows_sdk.run_managed_fixture(
                    native, selected, "dotnet", {}, root / "accepted", (), project
                )
            output = Path(dotnet.build_managed.call_args.kwargs["properties"]["OutDir"])
            self.assertEqual(output.parent, root)
            self.assertFalse(output.exists())
            self.assertEqual(dotnet.build_managed.call_args.args[1], project)
            artifacts.stage_native.assert_called_once_with(
                root / "accepted/desktop_actions.dll", output / "desktop_actions.dll"
            )
            run.assert_called_once_with(
                ["dotnet", str(output / "Custom.Tests.dll")], cwd=root, env={}, check=True
            )

    def test_windows_build_verifies_the_selected_target_toolchain(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            native = SimpleNamespace(root=root)
            windows = Mock(MSVC_TARGETS={"arm64": "aarch64-pc-windows-msvc"})
            windows.build_library.return_value = root
            windows.verify_artifact.return_value = (
                root,
                {
                    "toolchain": {
                        "backend": "msvc",
                        "host": "aarch64-pc-windows-msvc",
                        "target": "x86_64-pc-windows-msvc",
                    }
                },
            )
            headers = Mock()
            selected = {"c_headers": headers, "windows": windows}.__getitem__
            windows_sdk.build_sdk(native, selected, "tools", {}, "arm64")
            headers.prepare_generated.assert_called_once_with(root, env={})
            windows.build_library.assert_called_once_with(
                native, {}, "tools", "x64", native_host="arm64"
            )


class AcceptancePublicationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.destination = self.root / "published"
        self.artifacts = load("artifacts")

    def stage(self, name, package_bytes):
        stage = self.root / name / "package-pair"
        stage.mkdir(parents=True)
        (stage / "pair.nupkg").write_bytes(package_bytes)
        receipt = {
            "schema": 1,
            "runtime": "win-x64",
            "outputs": self.artifacts.hashes(self.artifacts.files(stage), stage),
        }
        self.artifacts.write_json(stage / nuget.WINDOWS_RECEIPT, receipt)
        return stage, receipt

    def test_publisher_verifies_the_moved_receipt(self):
        stage, receipt = self.stage("first", b"first candidate")
        windows_sdk.publish_acceptance(stage, self.destination, self.artifacts, receipt)
        self.assertFalse(stage.exists())
        windows_sdk.verify_acceptance(self.destination, self.artifacts, receipt)
        self.assertEqual((self.destination / "pair.nupkg").read_bytes(), b"first candidate")

    def test_receipt_rejects_a_changed_published_pair(self):
        stage, receipt = self.stage("first", b"accepted")
        windows_sdk.publish_acceptance(stage, self.destination, self.artifacts, receipt)
        (self.destination / "pair.nupkg").write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "output differs from its receipt"):
            windows_sdk.verify_acceptance(self.destination, self.artifacts, receipt)

    def test_invalid_moved_pair_restores_the_previous_verified_pair(self):
        first, old_receipt = self.stage("first", b"first candidate")
        windows_sdk.publish_acceptance(first, self.destination, self.artifacts, old_receipt)
        stage, new_receipt = self.stage("next", b"second candidate")
        verify = windows_sdk.verify_acceptance

        def tamper_after_move(directory, artifacts, expected=None):
            if directory == self.destination and expected == new_receipt:
                self.assertFalse(stage.exists())
                (directory / "pair.nupkg").write_bytes(b"changed after publication")
            return verify(directory, artifacts, expected)

        with patch.object(windows_sdk, "verify_acceptance", side_effect=tamper_after_move):
            with self.assertRaisesRegex(ValueError, "output differs from its receipt"):
                windows_sdk.publish_acceptance(stage, self.destination, self.artifacts, new_receipt)

        windows_sdk.verify_acceptance(self.destination, self.artifacts, old_receipt)
        self.assertEqual((self.destination / "pair.nupkg").read_bytes(), b"first candidate")


if __name__ == "__main__":
    unittest.main()
