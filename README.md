# DesktopActions

Rust SDK for planning and executing desktop actions on Windows and macOS.
The macOS adapter uses AppKit and Accessibility. The Windows adapter performs
native effects through the same plans and result reducer. Check the plan for the
selected platform to determine whether an operation is available.

## Ownership

- `crates/core`: the authoritative catalog, action codec, input normalization,
  physical shortcut parser, execution plans, permission metadata, result codecs/reduction and bounded execution state.
- `crates/macos`: typed action runs and macOS keyboard, workspace, application,
  window and subprocess workers.
- `crates/windows`: the native Windows adapter.
- `fixtures`: standalone SDK consumers and SDK-specific distribution checks.

Window geometry, placement requests and display selection belong to the separate
[WindowManagement SDK](https://github.com/naviapps/window-management). Application discovery,
launch and process operations belong to
[DesktopApplications](https://github.com/naviapps/desktop-applications). DesktopActions composes
those resources into actions. Hosts own persistence, permission prompts, product limits,
gesture matching and product UI.

## Contents

- [Installation](#installation), [macOS execution](#macos-execution) and
  [inspect an action](#inspect-an-action)
- [Draft input evaluation](#draft-input-evaluation), [platform boundaries](#platform-boundaries), [saved action JSON](#saved-action-json)
  and [saved-data migrations](#saved-data-migrations)
- [Development and validation](#development-and-validation)
- [Windows execution and acceptance](docs/WINDOWS.md)

## Installation

The public `desktop-actions` crate requires Rust 1.99 or later and the target
platform linker. It performs deterministic planning without linking a native
desktop adapter. Pin a full published DesktopActions commit in `Cargo.toml`.

```toml
[dependencies]
desktop-actions = { git = "https://github.com/naviapps/desktop-actions.git", rev = "<FULL_PUBLISHED_COMMIT_SHA>" }
```

If the client constructs window request values, also declare `window-management`
with the revision in the selected DesktopActions commit's `Cargo.toml` so both
crates use the same Rust types.

```toml
window-management = { git = "https://github.com/naviapps/window-management.git", rev = "<WINDOW_MANAGEMENT_COMMIT_FROM_SELECTED_SDK>" }
```

For native Windows execution, add `desktop-actions-windows` from the same
repository and revision. See the [Windows guide](docs/WINDOWS.md) for available
effects and target-checked execution.

For native macOS execution, add `desktop-actions-macos` from the same
repository and revision.

See the [historical C ABI setup](https://github.com/naviapps/desktop-actions/blob/6f4d1a4f4d61481e9d33c64c6181b9d78969d666/README.md#c)
for an earlier published revision.

## macOS execution

Create an `ActionRun` with `ActionRun::for_action(&action, Platform::Macos)` and
start it with `advance(0, AdvanceOutcome::Begin)`. Obtain host approval for each
returned step and complete the prerequisites from `StepInfo::prerequisites` in
order. Select the handler using `StepInfo::dispatch` and advance with the step's ID
and `AdvanceOutcome::Commit` once dispatch stages the result. Use the applicable
`AdvanceOutcome` for permission denial, unavailable System Events or dispatch
failure. For `Dispatch::Host`, advance with `Commit` to let the SDK classify the
instruction. Call `report` after `advance` returns `Ok(None)`. Rust measures
attempts and selects fallbacks.

- For the `StartSystemEvents` prerequisite, call `system_events_readiness::begin`
  on the main thread after host approval. The SDK shares a nonactivating launch
  and bounded readiness polling across callers. Call
  `system_events_readiness::cancel` with the returned waiter ID from any thread.
- Use `ActionRun::perform_step` for keyboard, focused-window, workspace and
  frontmost application instructions. Layout-aware editing, windows, workspace
  and frontmost application control require the main thread. Keyboard, workspace
  and application control also require a synchronous check that returns `true`
  to proceed. An unavailable editing layout yields an unsupported-action outcome.
- Use `ActionRun::perform_step_with_window_placement` for host-selected window
  placement. The synchronous main-thread callback receives the planned placement
  request. The host validates its target, chooses the display fallback and returns
  an `ActionResult` for the run to stage. Other instructions use standard dispatch.
- Use `ActionRun::begin_application_launch` on the main thread with a synchronous
  `is_cancelled` check. Completion can run inline or on another thread after the
  result is staged. Advance the run after completion.
- Use `ActionRun::perform_subprocess` on a blocking worker for AppleScript and
  screen capture. Keep its single-use `subprocess::Control` alive until the call
  reaps the child and returns. The control can be cancelled from another thread.
  AppleScript preserves the native error number while discarding captured
  diagnostics.
- For a Shortcut picker, pass `subprocess::Request::shortcuts` to
  `subprocess::Control::run` on a blocking worker with a timeout and output
  limit. The request runs the fixed `list` command, returning sorted names after
  the child is reaped.

Hosts own permission prompts, scheduling, recovery and deadlines. Recheck approval
after awaiting permissions and immediately before dispatching a native effect.
If approval expires or the caller cancels, stop advancing and cancel outstanding
readiness or subprocess work. An OS request already accepted may complete.
Use the [System Permissions SDK](https://github.com/naviapps/system-permissions/blob/main/README.md#rust)
for platform permission queries.

Hosts that supply their own results and timing can use `claim_manual` and
`record_manual`. Claim with `include_native_step` set to `true` to inspect every
instruction. Record `None` as the result to commit a staged native outcome.
Choose one progression protocol per run.

### Execution reports

`RunReport` contains the `ActionExecutionReport` and Automation-denial metadata.
The report exposes ordered `attempts()` and the `final_result()` from the last
attempt. An attempt duration is optional and must be finite, nonnegative and
below 2⁶³ seconds. The Rust result types validate their JSON through Serde,
including duplicate fields and inconsistent report history.

`ActionError::new` supplies a default diagnostic for an empty message and
validates the error fields. `ActionError::apple_script_failure` classifies a
sanitized AppleScript failure and retains its native error number.

### Host scheduling

Use `ExecutionPool::new` to set capacity and a default timeout, then `reserve`
to admit work. Supply times in nanoseconds from a consistent monotonic clock.
Check for cancellation and expiration before starting native effects. The pool
arbitrates terminal delivery and checks the deadline even if the timer is
delayed. Call `finish` when the worker returns to release capacity, including
after cancellation or timeout.

Use `ActionSequence::next_action` and `record` to claim and record actions in
order. `SequenceFailureBehavior` determines whether a completed failure or skip
stops the sequence. Cancellation, timeout and capacity rejection always stop
it. An empty sequence completes successfully.

## Inspect an action

Use `catalog()` for stable identifiers, input descriptors and capability
metadata. Capabilities describe host-policy considerations such as focused-window
availability, interactive selection, destructive actions and retry behavior.

Use `Plan::for_kind` to preview availability and permission requirements. Use
`Plan::for_action` to validate the concrete request and inspect its ordered
instructions, fallback roles and permission metadata. Check
`ActionKind::supported_platforms` for adapter availability. Successful execution
also depends on input, permissions and installed targets.

## Draft input evaluation

Use `TextInputRequest::evaluate` to get normalized and confirmed text proposals
for a draft. Provide the target platform and any known Shortcut names or
directory observations. Evaluation checks the request against the executable
plan and leaves the original draft with the host. The host owns localized copy,
picker commands and when to apply the result.

Use `TextInputRequest::evaluate_with_directory_lookup` for a synchronous host
directory check. The callback receives the normalized path at most once, for a
valid folder request with no prior directory observation.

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

Use `ActionRequest::decode_envelope` for an envelope, `ActionRequest::decode`
for a bare action and `ActionInput::decode` for tagged input.
`ActionInput::normalized_text` returns the trimmed slice of the original string.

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

The full check uses mise 2026.10.15 or later and the developer tools for the
target platform. [`sdk-tooling.toml`](sdk-tooling.toml) pins public SDK Tooling and
declares SDK-owned fixtures. Run from the repository root.

```sh
mise trust mise.toml
mise install
mise exec -- cargo fetch --locked
mise run check
```

`mise install` may download tools. On macOS, select Xcode with `DEVELOPER_DIR`
when needed. `mise run check` combines the Rust source checks with the shared
lints from `check-quality`. The first invocation of SDK Tooling can fetch its
pinned revision without private credentials. The [SDK workflow](.github/workflows/check.yml)
checks the Rust workspace on macOS 26 and Windows x64.

### Consumer installation check

Fetch the locked dependencies, then use SDK Tooling to build the installed
Rust consumer and verify its resolved Git dependencies in separate mirrors.

```sh
mise exec -- cargo fetch --locked
mise run sdk-tooling -- rust-c-consumers --language rust --git-dependencies-from-lock
```

Run the check from a clean committed checkout. Shallow producer checkouts also
need a complete mirror or bundle via `--git-source`. A fresh Cargo cache may
fetch public crates.

### Native System Events acceptance

The [Rust readiness probe](crates/macos/examples/system_events_readiness_acceptance.rs)
requires a naturally cold graphical session in an owned macOS VM. Build it with
`cargo build --locked -p desktop-actions-macos --example system_events_readiness_acceptance`.
Use a [VM Runner source snapshot](https://github.com/naviapps/vm-runner/blob/main/docs/LOCAL-VERIFICATION.md)
and pass the lease as `NAVI_DESKTOP_ACTIONS_OWNED_SYSTEM_EVENTS`. Run
`target/debug/examples/system_events_readiness_acceptance`.
Require `DESKTOP_ACTIONS_NATIVE_SYSTEM_EVENTS_COLD_START_CHECKED` for cold-start
evidence. The probe reports a skip if System Events is running or the session
has no foreground application.

### Distribution verification

Dispatch the macOS and Windows checks in
[`naviapps/sdk-tooling`](https://github.com/naviapps/sdk-tooling) with the full SDK
commit SHA from `main`. The `[distribution]` section of
[`sdk-tooling.toml`](sdk-tooling.toml) declares the commands for each platform.

```sh
gh workflow run check-sdk-distribution.yml -R naviapps/sdk-tooling \
  -f sdk=desktop-actions -f "revision=$(git rev-parse HEAD)"
```

The macOS job tests the [Python distribution drivers](distribution/) and runs
the [installed Rust consumer](fixtures/consumers/) with public Git mirrors.
The Windows job runs the Rust workspace checks and builds the x64 Rust desktop
fixture. See the [Windows acceptance guide](docs/WINDOWS.md#windows-ci-and-owned-acceptance)
for live desktop checks on an owned worker.

Run the macOS distribution plan locally on a clean commit with
`mise run check-distribution`.

### Documentation and static checks

Run `mise run check-quality` to check documentation formatting and workflows.
Use `mise run sdk-tooling -- quality format` to format source files.

## License

This SDK is licensed under the [MIT License](LICENSE).

[`ThirdParty/`](ThirdParty/) holds manually sourced upstream notices. The
[objc2 notice manifest](ThirdParty/registry-upstream-notices.json) identifies the
crate archives and their source commits. The selected objc2 packages use the
MIT terms in the [upstream license text](https://github.com/madsmtm/objc2/blob/ee9a7ada2131f5944b8750428e265c15632f2a19/LICENSE-MIT.txt).
