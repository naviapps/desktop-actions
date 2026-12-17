# DesktopActions

Desktop action SDK with Rust interfaces on Windows and Rust, Swift and C
interfaces on macOS.
The Rust macOS adapter uses AppKit and Accessibility. The Rust Windows adapter performs
native effects through the same plans and result reducer. Catalog presence alone
does not mean that an operation is available on a particular OS. Native runtime
coverage belongs to its recorded source, platform and test conditions.

## Ownership

- `crates/core`: the authoritative catalog, action codec, input normalization,
  physical shortcut parser, execution plans, permission metadata, result codecs/reduction and bounded execution state.
- `crates/ffi`: owned C JSON results, execution handles and macOS keyboard,
  workspace, application, window and subprocess adapters.
- `Sources`: Swift action values, planning and host-configured scheduling.
- `crates/windows`: the native Windows adapter.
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
- [Swift action model](docs/swift.md)
- [C installation and macOS execution](#c)

## Installation

### Swift

Check out the desired DesktopActions revision in a sibling directory. Install the
[development tools](#development-and-validation) and run
`mise run prepare-native` in the SDK checkout. This builds the universal
DesktopActions framework and prepares WindowManagement at the revision in `Cargo.lock`.

Use a local SwiftPM dependency to select `DesktopActions` for action values and
planning. For native effects, select the `CDesktopActions` product and import
the generated C interface directly. This example uses `Sources/ActionClient/main.swift`
as its entry point.

```swift
// swift-tools-version: 6.3
import PackageDescription

let package = Package(
  name: "ActionClient",
  platforms: [.macOS(.v26)],
  dependencies: [
    .package(path: "../desktop-actions"),
  ],
  targets: [
    .executableTarget(
      name: "ActionClient",
      dependencies: [
        .product(name: "DesktopActions", package: "desktop-actions"),
      ]),
  ]
)
```

Clients that construct window request values can also depend on
`../desktop-actions/.deps/window-management` and select `WindowManagement`.
Hosts with a prepared checkout at the same revision can set
`WINDOW_MANAGEMENT_PACKAGE_PATH` to share it across the SwiftPM graph.
Retain the client's `Package.resolved` to record its remote dependencies.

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

For native Windows execution, add `desktop-actions-windows` from the same
repository and revision. See the [Windows guide](docs/WINDOWS.md) for available
effects and target-checked execution.

### C

For C on macOS 26 or later, run `mise run sdk-tooling -- xcframework --ensure` and install
`CDesktopActions.framework` from `Artifacts/CDesktopActions.xcframework/macos-arm64_x86_64`.
Preserve the framework symlinks and retained notices. Use the Clang from the macOS
developer tools and include `<CDesktopActions/desktop_actions.h>`. Set
`framework_dir` to the absolute directory containing the installed framework:

```sh
xcrun clang -std=c17 -mmacosx-version-min=26.0 consumer.c \
  -F "$framework_dir" -framework CDesktopActions \
  -Xlinker -rpath -Xlinker "$framework_dir" -o consumer
```

The C ABI is 25. Keep the header and binary from the same SDK revision. Use
`desktop_actions_inspect` for action plans, catalog previews and permission
metadata. `desktop_actions_action_is_executable` checks availability directly.

For a managed macOS run, call `desktop_actions_macos_run_advance` with ID zero
and `DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN`. Each claimed step supplies its ID,
dispatch handler and ordered prerequisites. Unused prerequisite slots use
`DESKTOP_ACTIONS_MACOS_PREREQUISITE_NONE`. Authorize each step and handle its
prerequisites in order. Advance with that ID and `DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT`
after native dispatch stages its result. Use the same outcome to approve a
host instruction for Rust classification, or supply a typed denial, unavailable
System Events or dispatch failure. On cancellation, abandon the run after
ending or handing off outstanding native work. Rust measures attempts and
owns fallback selection. On `FINISHED`, read the report with
`desktop_actions_run_report`. `FINISHED` and `INVALID` return ID zero.

Clients that supply their own outcomes and timing can use the manual
`desktop_actions_macos_run_next` with `desktop_actions_run_record`. Set
`include_step` to 1 for every step's JSON or 0 to receive JSON for host
steps only. `desktop_actions_run_next` provides the full JSON envelope. Both
claim functions share one pending step. Release owned JSON with
`desktop_actions_json_destroy`. Use one progression protocol for each run.

For `start-system-events`, approve the prerequisite in the host, then call
`desktop_actions_macos_begin_system_events_readiness` on the main thread. The SDK
shares a nonactivating launch and bounded readiness polling across callers.
Cancel a pending caller by its returned ID with
`desktop_actions_macos_cancel_system_events_readiness` from any thread.
Pass a sanitized failure to `desktop_actions_error_create` as
`{"appleScriptFailure":{"appleScriptErrorNumber":-600}}` to classify it in Rust.
After permission and authorization checks, call `desktop_actions_macos_perform_step`
with the run and claimed step ID for focused-window, keyboard, workspace and frontmost
application control instructions.
Workspace instructions cover URL opens, folder opens and Shortcut runs. Use the
main thread for workspace instructions, frontmost application control, focused windows
and layout-aware editing. Keyboard, workspace and application control instructions require a synchronous cancellation check that
returns one to proceed. The native dispatcher takes operands from the run and
stages the outcome on a return of zero. Copy any diagnostic message
before the callback returns. In the manual protocol, record a staged outcome
with null data and zero length, supplying the measured duration. An unavailable
editing layout yields an unsupported-action outcome. For an application launch, call
`desktop_actions_macos_begin_application_launch` on the main thread with an owned completion
context and a synchronous cancellation check. The callback can run inline or on a different
thread and receives any diagnostic after Rust stages the outcome. Record the staged result
after completion. A cancelled caller can abandon the run when dispatch returns.
After the same permission and authorization checks, dispatch
AppleScript and screen capture on a blocking worker with
`desktop_actions_macos_perform_subprocess_step`, a run and a single-use subprocess
control. Cancellation can signal the control concurrently. The call returns after
reaping the child and stages the result for the same record operation.
AppleScript preserves the native error number while discarding captured diagnostics.
For a Shortcut picker, call `desktop_actions_macos_subprocess_run` with the
`shortcuts` capture, a timeout and an output limit. Rust runs the fixed `list`
command, returns sorted names and reaps the child before delivering the result.

Hosts own approval, permission prompts, recovery, and deadlines. Recheck approval
after awaiting permissions and immediately before dispatching a native effect.
If approval expires or the caller cancels, stop advancing the run and cancel
pending subprocess or readiness work. An OS request already accepted may complete.
Use the [System Permissions SDK](https://github.com/naviapps/system-permissions/blob/main/README.md#rust)
for platform permission queries.

Inspection and execution expose the same instructions.
Physical shortcuts use `key-event` with an ANSI key code on macOS and
`windows-physical-key` with a HID usage on Windows. Media controls use `system-key`
with the target platform's key code. Copy each
`desktop_actions_json_view` result before calling
`desktop_actions_json_destroy` on its owner if the bytes are needed afterward.

## Inspect an action

After installing the Swift package, construct and validate a request without native effects:

```swift
import DesktopActions

let action = ActionRequest.openURL("https://example.com")
let supportedOnMacOS = action.kind.supportedPlatforms.contains(.macOS)
let windowsPlan = action.plan(for: .windows)
let isExecutable = windowsPlan.isExecutable
let permissionHints = windowsPlan.permissionHints
let saved = try ActionCodec.encode(action)
let restored = try ActionCodec.decode(saved)
```

Swift `ActionRequest.plan(for:)` inspects either adapter,
including its ordered instructions, fallback roles and permission metadata. Preflight
does not query permissions, discover installed targets or execute the request.
`ActionPreflight.inspectKind(_:on:)` previews availability and privacy requirements
before the host collects input.
Plan an actual request to validate its input and inspect its instructions.

For live macOS execution, use the [C interface](#c).
For live Windows execution, see the [Windows guide](docs/WINDOWS.md).

## Platform boundaries

Swift window-action callers import `WindowManagement` for request values.
`ActionKind.supportedPlatforms` derives adapter availability from Rust plans.
The result does not prove valid input, permission,
installed targets or successful effects.

| Action                          | Boundary                                                                                                                                                                            |
| ------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `closeForegroundWindow`         | Requests close of one captured window on macOS and Windows, allowing save prompts or refusal. No keyboard or application-termination fallback. Unsafe to retry after focus changes. |
| `minimizeFocusedWindow`         | Requests minimization of one captured window. Unsafe to retry because success transfers focus.                                                                                      |
| `toggleFocusedWindowFullScreen` | macOS Accessibility only, with no keyboard fallback. Retrying can reverse the transition or affect a different window.                                                              |
| `launchApplication`             | macOS accepts a name, bundle identifier or `.app` path; an explicit path targets only that installation, allowing reuse of that copy. Windows requires an absolute `.exe` path.     |

The macOS adapter resolves explicit `.main` placement to the system's primary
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
reports compare by value in Swift, including exact diagnostic spelling,
attempt order, and the distinction between absent and zero durations. Run results
compare their status and execution report. Sequence reports compare their status,
aggregate success and ordered deliveries.

For Swift's nested Codable behavior,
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

For Rust changes, use the [pinned Rust toolchain](rust-toolchain.toml), run
`cargo fetch --locked` once, then run the Cargo checks directly. The
`mise run --skip-tools check-source` task runs the same commands using the
installed Rust toolchain.

```sh
cargo fmt --all -- --check
cargo clippy --workspace --all-targets --locked --offline -- -D warnings
cargo test --workspace --locked --offline
```

Run `mise run test` for strict Swift tests with Xcode and Swift 6.3 or
newer on macOS 26 or newer.

The full check also needs the [pinned Rust toolchain](rust-toolchain.toml) and
mise 2026.10.15 or later. [`sdk-tooling.toml`](sdk-tooling.toml) pins
public SDK Tooling and declares SDK-owned fixtures. Run from the repository root.

```sh
mise trust mise.toml
mise install
mise exec -- rustup target add aarch64-apple-darwin x86_64-apple-darwin
mise exec -- cargo fetch --locked
mise run check
```

`mise install` may download tools. Select Xcode with `DEVELOPER_DIR` when needed.
For local host development, use `WINDOW_MANAGEMENT_PACKAGE_PATH` to share the host's
prepared Window Management checkout. The default checkout reuses verified frameworks
without fetching its Cargo dependencies. For an absent or stale framework, preparation
uses the dependency's pinned Rust toolchain and SDK Tooling producer.
Set `SDK_MACOS_FRAMEWORK_CACHE` to the absolute path of a private local
directory to share verified framework builds with other local consumers.
Local preparation uses the cache when the dependency and build inputs match.

`mise run check` runs the Rust source checks, binding validation, strict Swift tests
and the standalone Swift consumer. Run `mise run check-bindings` for
shared lint and generated C header validation. The first invocation of the
shared tool can fetch its pinned revision without private credentials. The
[SDK workflow](.github/workflows/check.yml) runs the Swift tests and consumer on
macOS 26 and 27 and the Rust workspace tests on Windows x64.

SDK Tooling extracts the selected Cargo dependency notices from the locked crate
archives during native builds. It verifies the standard library notice from the
pinned compiler against its bundled Rust release snapshot and includes the Rust
license originals in the framework. [`ThirdParty/`](ThirdParty/) holds the
manually sourced upstream notices. The objc2 upstream notice manifest identifies
the crate archives and their source commits. The selected objc2
packages use the MIT terms from the [upstream license text](https://github.com/madsmtm/objc2/blob/ee9a7ada2131f5944b8750428e265c15632f2a19/LICENSE-MIT.txt).

### Consumer installation checks

The independent clients use injected desktop effects.

- `mise run test-consumer` imports the Swift and C products and checks
  codecs, validation, platform planning, bounded scheduling and C ABI agreement.
- `mise run sdk-tooling -- rust-c-consumers --language c` runs placement and
  Accessibility assertions against the copied framework, public header and
  retained notices. Prepare it first with `mise run sdk-tooling -- xcframework --ensure`.

For a focused Rust Git check, fetch the locked workspace dependencies first.
SDK Tooling verifies the resolved WindowManagement checkout in a separate mirror.

```sh
mise exec -- cargo fetch --locked
mise run sdk-tooling -- rust-c-consumers --language rust --git-dependencies-from-lock
```

Run the Rust and C checks from a clean committed checkout. Shallow producer
checkouts also need a complete mirror or bundle via `--git-source`. A fresh
Cargo cache may fetch public crates.

### Native System Events acceptance

The Rust readiness probe requires a naturally cold graphical session in an owned
macOS VM. Build it with
`cargo build --locked -p desktop-actions-ffi --lib --example system_events_readiness_acceptance`.
Use a [VM Runner source snapshot](https://github.com/naviapps/vm-runner/blob/main/docs/LOCAL-VERIFICATION.md)
and pass the lease as `NAVI_DESKTOP_ACTIONS_OWNED_SYSTEM_EVENTS`. Run
`target/debug/examples/system_events_readiness_acceptance target/debug/libdesktop_actions_ffi.dylib`.
Require `DESKTOP_ACTIONS_NATIVE_SYSTEM_EVENTS_COLD_START_CHECKED` for cold-start
evidence. The probe reports a skip if System Events is running or the session
has no foreground application.

### Distribution verification

Dispatch the detailed macOS and Windows checks in
[`naviapps/sdk-tooling`](https://github.com/naviapps/sdk-tooling) with the full SDK
commit SHA from `main`. The `[distribution]` section of
[`sdk-tooling.toml`](sdk-tooling.toml)
declares the commands for each platform.

```sh
gh workflow run check-sdk-distribution.yml -R naviapps/sdk-tooling \
  -f sdk=desktop-actions -f "revision=$(git rev-parse HEAD)"
```

The Windows job runs the Rust workspace checks and builds the x64 Rust desktop
fixture. The macOS job checks the installed
Rust, C and Swift clients and archives the universal framework with its receipt.

Run the macOS commands from the distribution plan locally on a clean commit:

```sh
mise run check-distribution
```

This prepares the frameworks, builds the Swift products in release mode,
tests the [distribution drivers](distribution/), and runs the installed Rust and
C consumers with the public WindowManagement mirror in a temporary directory.
For a detailed Swift dependency-graph check, run `mise run prepare-native` followed by
`mise run sdk-tooling -- swift-consumer --distribution`.

Independent package consumers live in [`fixtures/consumers/`](https://github.com/naviapps/desktop-actions/tree/main/fixtures/consumers).
See the [Windows acceptance guide](docs/WINDOWS.md#windows-ci-and-owned-acceptance)
for live desktop checks on an owned worker.

### Native artifacts and checks

Install both Darwin Rust targets and fetch locked dependencies before building
the framework with `mise run sdk-tooling -- xcframework --ensure`. The `[native]`
section of [`sdk-tooling.toml`](sdk-tooling.toml) declares the artifact.
The build generates the C header and module map in `crates/ffi` and bundles them
in the framework. `mise run sdk-tooling -- xcframework --verify` checks it
against the generated declarations and its build receipt. Rust tests cover the input codec,
metadata invariants and platform plans. The C fixture checks typed projections,
error mapping, ownership and adapter behavior.

```sh
mise run sdk-tooling -- check-binding c
```

Keep `Resources/ThirdPartyNotices.txt` with the framework.

### Documentation and static checks

Run `mise run sdk-tooling -- quality check` to check source and workflows or
`mise run sdk-tooling -- quality format` to format source files.

## License

This SDK is licensed under the [MIT License](LICENSE).
