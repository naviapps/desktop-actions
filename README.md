# DesktopActions

Desktop action SDK with shared Rust semantics and Swift, C and .NET interfaces.
The macOS adapter uses AppKit and Accessibility. The Rust Windows adapter performs
native effects through the same plans and result reducer. Catalog presence alone
does not mean that an operation is available on a particular OS. Native runtime
coverage belongs to its recorded source, platform and test conditions.

## Ownership

- `crates/core`: the authoritative catalog, action codec, input normalization,
  physical shortcut parser, execution plans, permission metadata, result codecs/reduction and bounded execution state.
- `crates/ffi`: owned C JSON results and thread-safe execution handles.
- `Sources`: Swift values, optional SwiftUI inputs and the native macOS adapter.
- `crates/windows`: the native Windows adapter.
- `bindings/dotnet`: managed values and native interop.
- `Artifacts`: SwiftPM native frameworks and their build receipt.
- `fixtures`: standalone SDK consumers and SDK-specific distribution checks.

Window geometry, placement requests and display selection belong to the separate
[WindowManagement SDK](https://github.com/naviapps/window-management). Application discovery,
launch and process operations belong to
[DesktopApplications](https://github.com/naviapps/desktop-applications). DesktopActions composes
those resources into actions. Hosts own persistence, permission prompts, product limits,
gesture matching and product UI.

## Contents

- [Installation](#installation) and [inspect an action](#inspect-an-action)
- [Platform boundaries](#platform-boundaries), [saved action JSON](#saved-action-json)
  and [saved-data migrations](#saved-data-migrations)
- [Development and validation](#development-and-validation)
- [Windows execution and acceptance](docs/WINDOWS.md)
- Swift guides for [the shared action model](docs/swift.md),
  [macOS execution](docs/swift-macos.md)
  and [SwiftUI controls](docs/swiftui.md)
- [C header bundled in the framework](Artifacts/CDesktopActions.xcframework/macos-arm64_x86_64/CDesktopActions.framework/Versions/A/Headers/desktop_actions.h) and
  [.NET guide](bindings/dotnet/README.md)

## Installation

### Swift

Swift consumers add `https://github.com/naviapps/desktop-actions.git`, pin a full
commit ID and select `DesktopActions`, `DesktopActionsMacOS` or the optional `DesktopActionsSwiftUI`. The tracked native
framework needs no Rust build on the consumer's machine. Consumers that use window
request types directly also declare the `WindowManagement` product from the pinned
`window-management` dependency. The macOS adapter also consumes the pinned
`DesktopApplications` / `DesktopApplicationsMacOS` products from `desktop-applications`.

For example, this complete client manifest selects all three public products.
Replace the revision placeholder with the published 40-character commit ID of
the SDK build you intend to install. Put client source in
`Sources/ActionClient/main.swift`.

```swift
// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "ActionClient",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(
      url: "https://github.com/naviapps/desktop-actions.git",
      revision: "FULL_40_CHARACTER_PUBLISHED_COMMIT_ID"),
  ],
  targets: [
    .executableTarget(
      name: "ActionClient",
      dependencies: [
        .product(name: "DesktopActions", package: "desktop-actions"),
        .product(name: "DesktopActionsMacOS", package: "desktop-actions"),
        .product(name: "DesktopActionsSwiftUI", package: "desktop-actions"),
      ]),
  ]
)
```

The selected SDK revision's [Package.swift](Package.swift) owns its immutable
`desktop-applications` and `window-management` revisions and its public
`swift-subprocess` requirement. Retain the client's `Package.resolved` to record
the selected public dependency revisions. SwiftPM resolves these dependencies
without the SDK's developer tooling or package-path overrides.

### Rust

The public `desktop-actions` Rust crate requires Rust 1.99 or later and the target
platform linker. It performs deterministic planning without linking a native
desktop adapter. Select a full
published DesktopActions commit and copy its exact `window-management` revision
from that commit's `Cargo.toml` into the second placeholder:

```toml
[dependencies]
desktop-actions = { git = "https://github.com/naviapps/desktop-actions.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }
window-management = { git = "https://github.com/naviapps/window-management.git", rev = "<WINDOW_MANAGEMENT_COMMIT_FROM_SELECTED_SDK>" }
```

Declare `window-management` directly if the client constructs window request
values. Use the exact revision in the selected DesktopActions commit's
`Cargo.toml` so both crates use the same Rust types.

### C

For C on macOS 26 or later, install `CDesktopActions.framework` from
`Artifacts/CDesktopActions.xcframework/macos-arm64_x86_64`, preserving the
framework symlinks and retained notices. Use the Clang from the macOS developer
tools and include `<CDesktopActions/desktop_actions.h>`. Set `framework_dir` to
the absolute directory containing the installed framework:

```sh
xcrun clang -std=c17 -mmacosx-version-min=26.0 consumer.c \
  -F "$framework_dir" -framework CDesktopActions \
  -Xlinker -rpath -Xlinker "$framework_dir" -o consumer
```

The C ABI is 8. Keep the header and binary from the same SDK revision. A C client
needs neither Rust nor the SDK sources. Use `desktop_actions_inspect` with the
mode in the header for action plans, catalog previews and permission metadata.
`desktop_actions_action_is_executable` checks availability without building a
plan or returning JSON. For dedicated macOS editing actions,
`desktop_actions_run_next_with_permissions` supplies the lowercase ASCII logical
letter alongside the step. Copy each `desktop_actions_json_view` result before calling
`desktop_actions_json_destroy` on its owner if the bytes are needed afterward.

### .NET

Use [NaviApps.DesktopActions](bindings/dotnet/README.md#install) and its exact
`NaviApps.WindowManagement` dependency.

## Inspect an action

After installing the Swift package, construct and validate a request without native effects:

```swift
import DesktopActions

let action = ActionRequest.openURL("https://example.com")
let supportedOnMacOS = action.kind.supportedPlatforms.contains(.macOS)
let windowsPlan = action.plan(for: .windows)
let isExecutable = windowsPlan.isExecutable
let permissionHints = ActionPreflight.permissionHints(for: action)
let saved = try ActionCodec.encode(action)
let restored = try ActionCodec.decode(saved)
```

Swift `ActionRequest.plan(for:)` and .NET `ActionRequest.Plan` inspect either adapter,
including its ordered instructions, fallback roles and permission metadata. Preflight
does not query permissions, discover installed targets or execute the request.
Swift `ActionPreflight.inspectKind(_:on:)` and .NET `ActionCatalog.InspectKind`
preview availability and privacy requirements before the host collects input.
Plan an actual request to validate its input and inspect its instructions.

For the C# example and managed projections, see
[Inspect an action in .NET](bindings/dotnet/README.md#inspect-an-action).

For live macOS execution and host permission hooks, see the
[macOS API guide](docs/swift-macos.md).
For live Windows execution, see the [Windows guide](docs/WINDOWS.md).

## Platform boundaries

Swift window-action callers import `WindowManagement` for request values; .NET uses
`ActionRequest.PlaceWindow` / `MoveWindow` with that SDK's request classes.
`ActionKind.supportedPlatforms` / .NET `ActionDescriptor.SupportedPlatforms` derive
adapter availability from Rust plans; they do not prove valid input, permission,
installed targets or successful effects.

| Action                          | Boundary                                                                                                                                                                            |
| ------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `closeForegroundWindow`         | Requests close of one captured window on macOS and Windows, allowing save prompts or refusal. No keyboard or application-termination fallback. Unsafe to retry after focus changes. |
| `minimizeFocusedWindow`         | Requests minimization of one captured window. Unsafe to retry because success transfers focus.                                                                                      |
| `toggleFocusedWindowFullScreen` | macOS Accessibility only, with no keyboard fallback. Retrying can reverse the transition or affect a different window.                                                              |
| `launchApplication`             | macOS accepts a name, bundle identifier or `.app` path; an explicit path targets only that installation, allowing reuse of that copy. Windows requires an absolute `.exe` path.     |

The default macOS executor resolves explicit `.main` placement to the system's primary
display, independently of the display containing the key window.

## Saved action JSON

Use the stable catalog identifier, such as `ActionKind.identifier` in Swift, for
`kind` in storage and IPC. The version 1 envelope contains `version` and
`action`. A bare action contains `kind` and, when required, an untagged
`input`. The input shape must match the selected kind. Omit `input` for
input-free actions. Standalone inputs use the tagged `shape` and `value` form.

Pass original UTF-8 bytes from disk or the network to the SDK codec before
language-level parsing. Rust rejects malformed UTF-8, duplicate fields, unknown
fields or action identifiers, unsupported versions, and missing, null, or
mismatched action input.

- In Swift, pass `Data` to `ActionCodec.decode` for an envelope, `decodeRequest`
  for a bare action, or `decodeInput` for standalone input. Use
  `ActionResultCodec` for errors, results, attempts and execution reports.
- In .NET, pass `ReadOnlySpan<byte>` to `ActionRequest.FromUtf8Envelope` for
  an envelope. Use `FromUtf8Json` on `ActionRequest`, `ActionInput`,
  `ActionError`, `ActionResult`, `ActionAttempt` or `ActionExecutionReport`
  for the corresponding bare payload.

The codec trims Unicode whitespace from text and rejects text that becomes
empty. Format characters such as U+200B keep their spelling. Planning rejects
NUL characters in folder, application and Shortcut inputs. Path expansion and
filesystem checks belong to the native adapters. Rust rejects unknown fields in
input and capability metadata and permission sets. It validates labels, example
values and each input descriptor's shape. Parameter metadata keeps the exact
UTF-8 spelling of its normalized labels for equality and owns its example JSON.

Rust validates result fields and orders permissions. Constructing an error with
an empty diagnostic message uses the default for its error code. A report's
final result must match its last attempt. Native failure codes remain distinct
from macOS privacy denials. Round trips preserve
finite duration and window-coordinate values exactly. Attempt duration is
optional, finite and nonnegative when present. Errors, results, attempts and
reports compare by value in Swift and .NET, including exact diagnostic spelling,
attempt order, and the distinction between absent and zero durations. Run results
compare their status and execution report. Sequence reports compare their status,
aggregate success and ordered deliveries.

In .NET, codec failures throw `ActionDataException` with a portable `Code` and
the unsupported `Version` when applicable. For Swift's nested Codable behavior,
see the [Swift coding guide](docs/swift.md#coding).

## Saved-data migrations

Hosts must migrate these saved identifiers before using the current strict codec:

| Previous identifier                            | Current identifier                                 |
| ---------------------------------------------- | -------------------------------------------------- |
| `action.system.mission-control`                | `action.system.show-window-overview`               |
| `action.system.mission-control-next-space`     | `action.system.switch-to-next-virtual-desktop`     |
| `action.system.mission-control-previous-space` | `action.system.switch-to-previous-virtual-desktop` |

Their input-free action shape and v1 envelope are unchanged. The old identifiers
are rejected; no aliases are installed. Preserve every other envelope field and
host draft while changing `kind`. A saved Windows `action.frontmost-application.quit`
previously requested one-window close: migrate it to `action.window.close` to retain
that behavior. Keep macOS `action.frontmost-application.quit` as application-wide quit.
If the saved platform is unknown, retain the original request for host resolution
rather than silently changing an application quit into a window close.
The input-free `action.window.close` / `closeForegroundWindow` is available on
macOS and Windows and is unsafe to retry because focus can change after a close.

## Development and validation

Run `make test` for strict Swift tests with Xcode and Swift 6.3 or newer on
macOS 26 or newer. Swift uses the tracked native framework.

The full check also needs the [pinned Rust toolchain](rust-toolchain.toml),
.NET 10 and mise 2026.10.15 or later. [`sdk-tooling.toml`](sdk-tooling.toml) pins
public SDK Tooling and declares SDK-owned fixtures. Run from the repository root.

```sh
mise trust mise.toml
mise install
mise exec -- cargo fetch --locked --target host-tuple
mise exec -- make check
```

`mise install` may download tools. Select Xcode with `DEVELOPER_DIR` when needed. For local host development, set
`DESKTOP_APPLICATIONS_PACKAGE_PATH` and `WINDOW_MANAGEMENT_PACKAGE_PATH` to the
same checkouts declared by that host. Without overrides SwiftPM uses immutable pins.
Keep the Rust and Swift revisions aligned for DesktopApplications and WindowManagement.

`make check` runs the source checks, Rust workspace tests and Clippy, strict
Swift tests and the standalone Swift consumer. The first invocation of the
shared tool can fetch its pinned revision without private credentials. The
[SDK workflow](.github/workflows/check.yml) runs the Swift tests and consumer on
macOS 26 and 27 and the Rust workspace tests on Windows x64.

### Consumer installation checks

The independent clients use injected desktop effects.

- `mise exec -- make test-consumer` imports every public Swift product and checks
  codecs, validation, platform planning and consumer-owned permission hooks.
- `mise exec -- make test-installed-c` runs placement and Accessibility assertions
  against the copied framework, public header and retained notices.

For a focused Rust Git check, supply a complete local WindowManagement mirror
or bundle containing the locked commit.

```sh
mise run sdk-tooling -- rust-c-consumers --language rust \
  --git-dependency-source https://github.com/naviapps/window-management.git=/path/to/window-management.bundle
```

Run the Rust and C checks from a clean committed checkout. Shallow producer
checkouts also need a complete mirror or bundle via `--git-source`. A fresh
Cargo cache may fetch public crates.

### Distribution verification

Dispatch the detailed macOS and Windows checks in
[`naviapps/sdk-tooling`](https://github.com/naviapps/sdk-tooling) with the full SDK
commit SHA from `main`. The `[distribution]` section of
[`sdk-tooling.toml`](sdk-tooling.toml)
declares the commands for each platform.

```sh
gh workflow run check-sdk-distribution.yml -R naviapps/sdk-tooling \
  -f sdk=desktop-actions -f "revision=$(git rev-parse HEAD)" -f windows-on-arm=true
```

The Windows job verifies both x64 builds and runs the Native AOT consumer.
The macOS job combines the accepted DLLs with both macOS architectures in each
package. The workflow verifies the same primary package and exact dependency
on macOS ARM64, macOS x64 through Rosetta and Windows x64, including emulation
on Windows 11 ARM64 when requested. Use the
[.NET installation guide](bindings/dotnet/README.md#install) to consume the packages.

Run the macOS commands from the distribution plan locally on a clean commit:

```sh
mise run sdk-tooling -- distribution check
```

This includes the installed Rust and C consumers and prepares the public
WindowManagement mirror in a temporary directory. Use
`mise exec -- make check-distribution` to verify the tracked framework, build
the Swift products in release mode and test the [distribution drivers](distribution/).
For a detailed Swift dependency-graph check, run
`mise run sdk-tooling -- swift-consumer --distribution`.

Independent package consumers live in [`fixtures/consumers/`](https://github.com/naviapps/desktop-actions/tree/main/fixtures/consumers).
See the [Windows acceptance guide](docs/WINDOWS.md#windows-ci-and-owned-acceptance)
for live desktop checks on an owned worker, including the pinned WindowManagement dependency.

### Build the macOS NuGet packages locally

Check out the desired DesktopActions commit and install the
[development tools](#development-and-validation). Run on macOS:

```sh
mise run sdk-tooling -- python -m distribution.verify_macos --retain-packages
```

The verifier uses the tracked frameworks and the WindowManagement revision in
`Cargo.lock`. It saves both packages and their SHA-256 receipts in
`.native-build/macos-packages/` after the independent consumers pass. Move an
existing `macos-packages/` feed before making another candidate.

### Build the combined NuGet packages locally

Use clean Windows and macOS checkouts at the same DesktopActions commit. On
the [prepared Windows worker](docs/WINDOWS.md#windows-ci-and-owned-acceptance),
set `VM_RUNNER_ARTIFACTS_DIR` to an existing absolute output directory you own.
On Windows ARM64, also install the pinned ARM64 .NET SDK for
[Native AOT](https://github.com/naviapps/sdk-tooling#windows-on-arm).

```powershell
mise run sdk-tooling -- python -m distribution.verify_windows --native-aot --export-native
```

Copy the contents of the resulting `sdk-windows/` directory to
`.native-build/windows/` in the macOS checkout, preserving the paths and
receipts. With the development tools installed there, pack the three runtimes.
The result file must be new.

```sh
mise run sdk-tooling -- distribution pack-nuget \
  --runtime osx-arm64 --runtime osx-x64 --runtime win-x64 \
  --result .native-build/combined-packages.txt
```

The packer verifies the Windows acceptance receipt and the tracked macOS
frameworks. Both packages and their SHA-256 receipts are in
`.native-build/packages/`.

### Native artifacts and package checks

A clean clone uses the tracked framework. Before rebuilding, install both Darwin
Rust targets and prepare all target dependencies with
`mise exec -- cargo fetch --locked`. Rebuild after changes to the Rust FFI or
other native build inputs with `mise exec -- make native`. The `[native]`
section of [`sdk-tooling.toml`](sdk-tooling.toml) declares the artifact.
The build generates the C header and module map in `crates/ffi` and bundles them
in the framework. `make native-verify` checks the framework against the
generated declarations and its build receipt. Rust tests cover the input codec,
metadata invariants and platform plans. Run the C and .NET fixtures separately
against the tracked framework to check typed projections, error mapping,
ownership and adapter behavior.

```sh
mise exec -- make test-c
mise exec -- make test-dotnet DOTNET_TEST_FLAGS='--package-source /path/to/local-feed'
```

Supply a local NuGet feed containing the pinned WindowManagement package.
The managed check uses a fresh package cache and leaves global NuGet sources
untouched. `DOTNET_BIN` selects an existing .NET executable.
Verify both macOS NuGet packages from the repository root:

```sh
mise run sdk-tooling -- python -m distribution.verify_macos
```

The verifier uses temporary snapshots of the current DesktopActions commit and
the public WindowManagement revision pinned in `Cargo.lock`. Add
`--window-management-source PATH` to use a local checkout, mirror or complete
Git bundle. Each SDK uses the Tooling revision recorded with its own framework.
The check audits both macOS RIDs and runs the consumers with the host .NET
architecture and a fresh package cache. Use `--retain-packages` to keep the
[verified macOS feed](#build-the-macos-nuget-packages-locally).
To check an existing package pair:

```sh
mise run sdk-tooling -- nuget-consumer /path/to/NaviApps.DesktopActions.0.1.0.nupkg --dependency /path/to/NaviApps.WindowManagement.0.1.0.nupkg
```

The package fixture checks codecs, platform planning, shared window requests/runtime and bounded execution
without posting input. Keep `ThirdParty/`, Rust provenance, framework
`Resources/ThirdPartyNotices.txt` and NuGet runtime notices intact.

### Documentation and static checks

Run `mise exec -- make lint` to check source and workflows or
`mise exec -- make format` to format source files.
Check Markdown with
`mise exec -- dprint check '**/*.md'`.

## License

This SDK is licensed under the [MIT License](LICENSE). Keep the
[third-party notices](ThirdParty/) with redistributed artifacts.
