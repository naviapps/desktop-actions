# NaviApps.DesktopActions

.NET 10 bindings for Rust-backed action planning, codecs and bounded execution.
`WindowsActionExecutor` performs live effects on Windows. On macOS, the
[Swift macOS adapter](https://github.com/naviapps/desktop-actions/blob/main/docs/swift-macos.md)
performs native effects.

## Install

Choose the full commit SHA of the DesktopActions revision you want from the
public `main` branch.

### Download the combined packages

While it is available, download `desktop-actions-nuget-<revision>-<attempt>` from
the successful
[SDK distribution run](https://github.com/naviapps/sdk-tooling/actions/workflows/check-sdk-distribution.yml)
for that SHA. The artifact contains `NaviApps.DesktopActions` at its root and
the matching `NaviApps.WindowManagement` in `dependencies/`.

The combined pair supports macOS 26 or later on ARM64 and x64, and Windows 11
x64. Use x64 .NET on Windows 11 ARM64. If the artifact is unavailable, you can
[build the combined pair locally](https://github.com/naviapps/desktop-actions/blob/main/README.md#build-the-combined-nuget-packages-locally)
with Windows and macOS hosts.

### Build the macOS packages locally

On macOS, [build the package pair for ARM64 and x64](https://github.com/naviapps/desktop-actions/blob/main/README.md#build-the-macos-nuget-packages-locally)
using source-built frameworks. Use `.native-build/macos-packages/` as the local feed.

### Build the Windows x64 packages locally

Set up an owned Windows worker using the
[Windows prerequisites](https://github.com/naviapps/desktop-actions/blob/main/docs/WINDOWS.md#windows-ci-and-owned-acceptance).
Replace `YOUR_FULL_COMMIT_SHA` with the selected SHA in this PowerShell example.

```powershell
git clone https://github.com/naviapps/desktop-actions.git
Set-Location desktop-actions
git checkout --detach YOUR_FULL_COMMIT_SHA
mise trust mise.toml
mise install python uv "cargo:cbindgen"
rustup target add x86_64-pc-windows-msvc
mise run sdk-tooling -- python -m distribution.verify_windows
```

The command checks both `win-x64` packages with independent consumers. It
writes `desktop-actions-win-x64/` under `.native-build/` by default or under
`VM_RUNNER_ARTIFACTS_DIR` when set. Find the primary package in `sdk-packages/`
and the dependency in `window-dependency-packages/`. `acceptance.json` records
both source revisions and the accepted file hashes.

### Restore the package pair

Verify each `.nupkg` against the `sha256` value in its adjacent `.nupkg.json`
receipt. Put both packages from the same build in one local feed. The native
ABI is 8.

In a new .NET 10 project directory, use the exact version in the package filename
and the absolute path to the local feed.

```sh
dotnet new console --framework net10.0 --no-restore
dotnet package add NaviApps.DesktopActions --version "[0.1.0]" --no-restore
dotnet restore --source "/absolute/path/to/sdk-packages" --packages .nuget-packages
```

Use a fresh cache whenever you switch candidates with the same version. Private
feeds must retain immutable package versions. Local packing and CI do not
publish or replace feed packages.

## Inspect an action

Put this example in `Program.cs` and run `dotnet run --no-restore`. It constructs
requests and inspects a plan without performing native effects.

```csharp
using NaviApps.DesktopActions;

var text = new ActionInput.Text("  https://example.com  ");
var open = ActionRequest.CreateWithInput("action.workspace.open-url", text);
var restoredText = ActionInput.FromJson(open.TypedInput!.ToJson());

var action = ActionRequest.Create("action.editing.copy");
var windows = action.Plan(ActionPlatform.Windows);
if (windows.Steps[0].Instruction is ActionMethod.KeyEvent key)
{
    Console.WriteLine(key.VirtualKeyCode);
}
```

`ActionPlanStep.Instruction` provides typed Rust plan values. Use
`ActionPlanStep.Method` for the owned wire JSON and `TypedExampleInput` on catalog
parameters for action construction. The catalog, text evaluation, text and
input-free request coding, and result codecs use source-generated JSON metadata.
Typed window inputs use the WindowManagement codecs. Result construction,
decoding and runner failure reporting work with `System.Text.Json` reflection
disabled.

For live effects, see the
[Windows guide](https://github.com/naviapps/desktop-actions/blob/main/docs/WINDOWS.md).
Hosts can opt into captured-foreground execution with
`WindowsActionExecutor.CaptureForegroundTarget` and `ExecuteForTargetAsync`.
The [SDK overview](https://github.com/naviapps/desktop-actions#saved-action-json)
describes saved data and migration.
