# DesktopActions

Desktop action SDK with Rust interfaces on Windows and macOS and a C interface on
macOS.
The Rust macOS adapter uses AppKit and Accessibility. The Rust Windows adapter performs
native effects through the same plans and result reducer. Catalog presence alone
does not mean that an operation is available on a particular OS. Native runtime
coverage belongs to its recorded source, platform and test conditions.

## Ownership

- `crates/core`: the authoritative catalog, action codec, input normalization,
  physical shortcut parser, execution plans, permission metadata, result codecs/reduction and bounded execution state.
- `crates/macos`: typed action runs and macOS keyboard, workspace, application,
  window and subprocess workers.
- `crates/ffi`: C declarations, ownership and JSON projections for the Rust implementation.
- `crates/windows`: the native Windows adapter.
- `Artifacts`: the native framework and its build receipt.
- `fixtures`: standalone SDK consumers and SDK-specific distribution checks.

Window geometry, placement requests and display selection belong to the separate
[WindowManagement SDK](https://github.com/naviapps/window-management). Application discovery,
launch and process operations belong to
[DesktopApplications](https://github.com/naviapps/desktop-applications). DesktopActions composes
those resources into actions. Hosts own persistence, permission prompts, product limits,
gesture matching and product UI.

## Contents

- [Installation](#installation) and [inspect an action](#inspect-an-action)
- [Draft input evaluation](#draft-input-evaluation), [platform boundaries](#platform-boundaries), [saved action JSON](#saved-action-json)
  and [saved-data migrations](#saved-data-migrations)
- [Development and validation](#development-and-validation)
- [Windows execution and acceptance](docs/WINDOWS.md)
- [C installation and macOS execution](#c)

## Installation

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

For native macOS execution, add `desktop-actions-macos` from that same revision.
Construct an `ActionRun` and start it with `advance(0, AdvanceOutcome::Begin)`.
For each returned step, obtain host approval and complete its prerequisites in
order. Dispatch by `StepInfo::dispatch`, then advance with that step ID and
`AdvanceOutcome::Commit` or the applicable preparation or dispatch failure.
Read the completed report after `advance` returns `Ok(None)`. The host supplies
main-thread scheduling, permission policy and cancellation. Use a blocking
worker for subprocess steps and keep their control alive until the child is
reaped. The C interface uses the same run and native workers.

### C

On macOS 26 or later, install the [development tools](#development-and-validation)
and run `mise run prepare-native` in the desired DesktopActions checkout. This
builds `Artifacts/CDesktopActions.xcframework` from the dependencies in
`Cargo.lock`. In Xcode, link the XCFramework directly and embed it with an app
that ships it. Swift hosts use `import CDesktopActions` for the C interface.

For a standalone C client, install `CDesktopActions.framework` from the
XCFramework's `macos-arm64_x86_64` directory. Preserve the framework symlinks and
retained notices. Use the Clang from the macOS developer tools and include
`<CDesktopActions/desktop_actions.h>`. Set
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

Inspection and execution expose the same instructions. Copy each
`desktop_actions_json_view` result before calling
`desktop_actions_json_destroy` on its owner if the bytes are needed afterward.

#### Execution reports

`desktop_actions_run_report` returns a JSON object containing the `outcome` and
the automation-denial metadata. The outcome contains ordered `attempts` and
the `finalResult`. The final result matches the last attempt when the report
contains attempts. Attempt duration is optional, finite and nonnegative.

To validate original bytes for a standalone error, result, attempt, or outcome,
use `desktop_actions_result_normalize` with kind 0, 1, 2, or 3 respectively.
Rust rejects malformed UTF-8, duplicate fields and inconsistent report history.
`desktop_actions_error_create` supplies the default diagnostic for an empty
message and keeps native failure codes distinct from macOS privacy denials.

#### Host scheduling

The host owns workers and decides capacity, deadlines and interactive exemptions.
Use `desktop_actions_execution_create` to create a pool and
`desktop_actions_execution_reserve` to admit work. Supply time in nanoseconds
from a consistent monotonic clock. Check for cancellation and expiration before
starting the worker's native effects. Rust arbitrates terminal delivery and
checks the deadline even if the timer is delayed. Call
`desktop_actions_execution_finish` when the worker actually returns to release
capacity, including after cancellation or timeout.

Use `desktop_actions_sequence_create` and the C sequence functions to claim and
record actions in order. The host chooses whether completed failures and skips
stop the sequence. Cancellation, timeout and capacity rejection always stop it.
Rust tracks progress and whether every action succeeded. An empty sequence
completes successfully.

## Inspect an action

Read `desktop_actions_catalog` in C or `catalog()` in Rust for stable identifiers,
input descriptors and capability metadata. Capabilities describe host-policy
considerations such as focused-window availability, interactive selection,
destructive actions and retry behavior.

Use `desktop_actions_inspect` in the [C interface](#c) or `Plan::for_kind` and
`Plan::for_action` in [Rust](#rust) to inspect the selected adapter. A kind preview
uses catalog input to describe availability and permission requirements. Inspect an
actual request to check its input and read its ordered instructions, fallback roles
and permission metadata. `supportedPlatforms` in the C catalog and
`ActionKind::supported_platforms` in Rust describe adapter availability for the input
form. Successful execution also depends on input, permissions and installed targets.

For live macOS execution, use the [C interface](#c).
For live Windows execution, see the [Windows guide](docs/WINDOWS.md).

## Draft input evaluation

Use `desktop_actions_text_input_evaluate` in C or `TextInputRequest::evaluate` in Rust
to get normalized and confirmed text proposals for a draft. Provide the target
platform and any known Shortcut names or directory observations. Evaluation checks
the request against the executable plan and leaves the original draft with the host.
The host owns localized copy, picker commands and when to apply the result.

Use `desktop_actions_text_input_evaluate_with_directory_lookup` for a synchronous
host directory check. The callback receives the normalized UTF-8 path at most once,
only for a valid folder request with no prior directory observation.

## Platform boundaries

| Action                          | Boundary                                                                                                                                                                            |
| ------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `closeForegroundWindow`         | Requests close of one captured window on macOS and Windows, allowing save prompts or refusal. No keyboard or application-termination fallback. Unsafe to retry after focus changes. |
| `minimizeFocusedWindow`         | Requests minimization of one captured window. Unsafe to retry because success transfers focus.                                                                                      |
| `toggleFocusedWindowFullScreen` | macOS Accessibility only, with no keyboard fallback. Retrying can reverse the transition or affect a different window.                                                              |
| `launchApplication`             | macOS accepts a name, bundle identifier or `.app` path; an explicit path targets only that installation, allowing reuse of that copy. Windows requires an absolute `.exe` path.     |

The macOS adapter resolves explicit `.main` placement to the system's primary
display, independently of the display containing the key window.

### Keyboard input

Shortcuts describe physical US-ANSI positions using USB HID usages. Meta means
Command on macOS and the Windows key on Windows. Control stays Control. Rust
parses F1–F24. The macOS ANSI adapter rejects unmapped positions. Windows supports
F1–F24 and rejects Fn combinations, including `fn+f11`. Return accepts `return`,
`enter`, `↩` (U+21A9) and `↩︎` (U+21A9 U+FE0E).

At dispatch, macOS resolves dedicated editing actions in the current input layout.
Explicit shortcuts use ANSI key codes on macOS and USB HID usages on Windows.
Plans label those instructions `key-event` and `windows-physical-key`, respectively.
Windows Select All and Find send Ctrl+A and Ctrl+F. The target application handles
Find. `SystemKey` maps consumer controls to macOS NX events or Windows media
virtual keys and reports unavailable brightness mappings.

## Saved action JSON

Use the stable catalog identifier for `kind` in storage and IPC. The version 1 envelope contains `version` and
`action`. A bare action contains `kind` and, when required, an untagged
`input`. The input shape must match the selected kind. Omit `input` for
input-free actions. Standalone inputs use the tagged `shape` and `value` form.

Pass original UTF-8 bytes from disk or the network to the SDK codec before
language-level parsing. Rust rejects malformed UTF-8, duplicate fields, unknown
fields or action identifiers, unsupported versions, and missing, null, or
mismatched action input.

- In Rust, use `ActionRequest::decode_envelope` for an envelope, `ActionRequest::decode`
  for a bare action and `ActionInput::decode` for tagged input.
- In C, use `desktop_actions_action_normalize` with envelope flag 1 for an envelope
  or 0 for a bare action. Use `desktop_actions_input_normalize` for tagged input.
  `desktop_actions_string_input_range` locates normalized text in the original UTF-8
  bytes without making a copy.

The codec trims Unicode whitespace from text and rejects text that becomes
empty. Format characters such as U+200B keep their spelling. Planning rejects
NUL characters in folder, application and Shortcut inputs. Path expansion and
filesystem checks belong to the native adapters. Rust rejects unknown fields in
input and capability metadata and permission sets. It validates labels, example
values and each input descriptor's shape. Parameter metadata keeps the exact
UTF-8 spelling of its normalized labels for equality and owns its example JSON.

Round trips preserve finite window coordinates exactly.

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

The full check also needs Xcode on macOS 26 or newer and mise 2026.10.15 or
later. [`sdk-tooling.toml`](sdk-tooling.toml) pins
public SDK Tooling and declares SDK-owned fixtures. Run from the repository root.

```sh
mise trust mise.toml
mise install
mise exec -- rustup target add aarch64-apple-darwin x86_64-apple-darwin
mise exec -- cargo fetch --locked
mise run check
```

`mise install` may download tools. Select Xcode with `DEVELOPER_DIR` when needed.

`mise run check` runs the Rust source checks and C binding validation. Run
`mise run check-bindings` for shared lint and generated C header validation.
The first invocation of SDK Tooling can fetch its pinned revision without
private credentials. The [SDK workflow](.github/workflows/check.yml) checks Rust
and the native framework on macOS 26 and the Rust workspace on Windows x64.

SDK Tooling extracts the selected Cargo dependency notices from the locked crate
archives during native builds. It verifies the standard library notice from the
pinned compiler against its bundled Rust release snapshot and includes the Rust
license originals in the framework. [`ThirdParty/`](ThirdParty/) holds the
manually sourced upstream notices. The objc2 upstream notice manifest identifies
the crate archives and their source commits. The selected objc2
packages use the MIT terms from the [upstream license text](https://github.com/madsmtm/objc2/blob/ee9a7ada2131f5944b8750428e265c15632f2a19/LICENSE-MIT.txt).

### Consumer installation checks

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
Rust and C clients and archives the universal framework with its receipt.

Run the macOS commands from the distribution plan locally on a clean commit:

```sh
mise run check-distribution
```

This prepares the framework, tests the [distribution drivers](distribution/), and runs the installed Rust and
C consumers with the public WindowManagement mirror in a temporary directory.

Independent Rust and C consumers live in [`fixtures/consumers/`](https://github.com/naviapps/desktop-actions/tree/main/fixtures/consumers).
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

Run `mise run check-bindings` to check documentation formatting and workflows or
`mise run sdk-tooling -- quality format` to format source files.

## License

This SDK is licensed under the [MIT License](LICENSE).
