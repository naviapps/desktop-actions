# Swift action model and planning

Describe desktop actions, inspect native plans and permission requirements, and serialize action payloads without
running live system integrations.

## Overview

`DesktopActions` projects the shared Rust model into Swift. Use it when a host app needs to store,
decode, and inspect actions before deciding whether to execute them.

The core target includes:

- `ActionDescriptor`, `ActionInputForm`, `ActionTextInputKind` and `ActionTextInputEvaluation` for Rust-owned input forms and pure draft evaluation
- `ActionRequest`, `ActionKind`, and `ActionCategory` for supported actions and action-kind metadata
- `ActionInput`, `ActionInputShape`, `ActionInputDescriptor`, and
  `ActionInputParameter` for host-supplied values and input requirements
- `ActionKindCapabilities` and `ActionRetryBehavior` for conservative host-policy metadata
- `ActionPlatform` and `ActionKind.supportedPlatforms` for Rust-derived adapter availability
- `ActionCodec` for versioned JSON action envelopes
- `ActionResultCodec` for strict original-byte execution-report JSON
- `ActionPlan` and `ActionPreflight` for inspecting instructions, permission requirements and hints
- `ActionRunner` for host-configured deadlines and bounded worker lifetimes
- `ActionResult`, `ActionError`, `ActionAttempt`, and `ActionExecutionReport` for execution
  reporting

Windowing actions carry `WindowPlacementRequest` and `WindowMoveRequest` values from
the separate `WindowManagement` module. Import that module when constructing those
payloads; its Rust core owns their normalization.

## Responsibility Boundary

The Rust core owns the action catalog, canonical identifiers, input descriptors,
capability metadata, JSON envelopes, strict action/input normalization, execution plans,
permission metadata, result validation/normalization, fallback progression and result reduction.
Reusable window request values and geometry
belong to the separate WindowManagement Rust core. The Swift facade supplies Codable
projections and scheduling for explicit host callbacks.

DesktopActions does not request permissions, post events, run commands, execute
AppleScript, open URLs, control windows, collect analytics, transmit data, or
persist action history. Those live integrations are provided by
`DesktopActionsMacOS` or the host app.

Use `ActionKind` when building a picker or command catalog before input is available:

```swift
import DesktopActions

let kind = ActionKind.openURL
let identifier = kind.identifier
let inputDescriptor = kind.inputDescriptor
let inputShape = inputDescriptor.shape
let parameterName = inputDescriptor.parameter?.name
let exampleInput = inputDescriptor.exampleInput
let requiresInput = inputDescriptor.requiresInput
let capabilities = kind.capabilities
let supportedOnWindows = kind.supportedPlatforms.contains(.windows)
let permissionHints = ActionPreflight.inspectKind(kind).permissionHints
```

When hosts create custom input metadata, `ActionInputParameter` returns `nil`
for blank labels or invalid example input, and `ActionInputDescriptor`
returns `nil` when the parameter is missing, unnecessary, or does not match the
descriptor shape. Both types delegate validation to the Rust metadata codec used
by the catalog boundary.

Use capabilities as conservative host-policy hints for focused-window
availability, interactive selection, destructive actions, and retry behavior.
Platform support describes an adapter implementation for the input form. It does
not establish valid caller input, installed targets, permission or effect success.

Create an `ActionRequest` once the host has the required input:

```swift
import DesktopActions

if let action = ActionKind.openURL.makeAction(input: .string("https://example.com")) {
  // Store or execute the action.
}
```

Live execution reports `ActionExecutionReport` values with ordered `ActionAttempt` records,
`ActionResult` summaries, and `ActionError` diagnostics. Windowing actions use explicit
`WindowPlacementRequest` and `WindowMoveRequest` payloads instead of duplicate fixed-placement
catalog cases.

`ActionRequest.showWindowOverview` opens Mission Control on macOS and Task View on Windows.
The macOS primary step launches `com.apple.exposelauncher` without Automation; its ordered
Control-Up fallback requires Accessibility. `ActionRequest.switchToNextVirtualDesktop` and
`ActionRequest.switchToPreviousVirtualDesktop` switch existing desktops (Spaces on macOS).
`ActionRequest.missionControlAppExpose` remains a macOS-only vendor operation.

`ActionRequest.quitFrontmostApplication` requests application-wide graceful termination
on macOS and is unsupported on Windows. `ActionRequest.closeForegroundWindow` requests
an ordinary close of one captured foreground window on both platforms. A close can show
a save prompt or be refused; acceptance does not confirm closure or saved data. There is
no process-termination or keyboard fallback, and hosts must not retry after focus changes.

Saved legacy Mission Control identifiers and Windows application-quit requests require
host migration before decoding. See the
[saved-data migration table](../README.md#saved-data-migrations)
for replacement identifiers and platform-sensitive handling; the SDK exposes no legacy aliases.

## Keyboard input

Shortcuts describe physical US-ANSI positions using USB HID usages, rather than Unicode
text or native numeric codes. Meta means Command on macOS and the Windows key on Windows;
Control stays Control. Rust accepts F1–F24, but the macOS ANSI adapter rejects unmapped
positions. Windows supports F1–F24 but has no Fn plan, including `fn+f11`; a custom plan
containing an unsupported shortcut is rejected as a whole. Return accepts `return`,
`enter`, bare `↩` (U+21A9) and `↩︎` (U+21A9 U+FE0E).

The plan describes dedicated macOS editing actions with `macosEditingKey`. The
native adapter resolves that letter in the current input layout at dispatch.
Explicit shortcuts compile to a physical `keyEvent` on macOS or a
`windowsPhysicalKey` with a USB HID usage. Windows Select All and Find use Ctrl+A and Ctrl+F through
its virtual-key route; the target application decides how to handle Find. Consumer
controls use Rust's separate `SystemKey` mapping: macOS NX events and Windows media
virtual keys. Unavailable brightness mappings are explicit. Constructing an event does
not prove that audio or display hardware handles it.

Hosts can validate shortcut input with
`ActionPreflight.isValidKeyboardShortcut(_:)` before saving or importing it.
The single-argument overload uses the macOS ANSI mapping. Pass an explicit platform
to inspect another adapter's key vocabulary. Rust parses physical shortcut
strings during validation and plan construction. Native dispatch uses the
prepared instruction. Saved requests retain their shortcut strings.

## Preflight

Use `ActionRequest.plan(for:)` to read the Rust plan for an explicit platform.
`ActionStep.method` projects each instruction into a typed value, including
shared window request types.
Plans, steps and permission hints compare by value. Instruction order and fallback
roles participate in comparison, and a screen-capture instruction owns its ordered
argument values. Text compares by its exact UTF-8 spelling so distinct paths and
names stay distinct in sets and dictionary keys.
Empty steps mean no platform plan. Invalid input becomes a
failure instruction before native lookup. Windows plans have empty macOS privacy
requirements, and native key codes belong to their plan's platform. The
single-argument `ActionPreflight.isExecutable` uses the macOS adapter. Pass a platform
to validate its plan without querying permissions or discovering targets.

Hosts that validate several requests in their own Rust boundary can encode
`requests.map(\.validationInput)` and validate the bare requests there. The
projection retains unnormalized string inputs so the validator can report invalid
requests. Use `ActionCodec` for saved actions.

```swift
import DesktopActions

let windows = ActionRequest.lockScreen.plan(for: .windows)
let instruction = windows.steps.first?.method
let canPlan = windows.isExecutable
```

## Results

Use `ActionResultCodec` for original-byte errors, results, attempts and reports.
`ActionAttempt.durationSeconds` retains the wire value. Its `duration` view
rounds to the nearest attosecond.

## Previewing an Action Kind

Use `ActionPreflight.inspectKind(_:on:)` to inspect a kind's availability and
privacy requirements for the selected platform before collecting input.
Plan the actual request to check its input and inspect its instructions.

## Bounded Execution

`ActionRunner` applies host-supplied capacity and deadlines around an explicit async
operation. A worker waits for its cancellation handle to be registered before it
can run the operation. The Rust pool arbitrates completion, cancellation and timeout
exactly once. The runner signals
worker cancellation before delivering a cancellation or timeout result.
Cancellation handlers may finish after delivery. Cancelled or
timed-out workers keep capacity until they return. Native effects already in progress
cannot be undone by cancelling the caller.

Completion checks the deadline even if timer scheduling is delayed, so a late result
cannot become success. Interactive timeout exemptions are an explicit host choice.
The C reducer rejects duplicate or out-of-order step results without advancing state.

`ActionRunner.runSequence` delivers requests in order using the same bounded
runner as individual requests. The host explicitly chooses whether completed
failures and skipped operations stop the sequence. Cancellation, timeout and
capacity rejection always stop: the native worker may still be acknowledging
cancellation, so a later request must not overlap it. A completed sequence has
delivered every request; inspect `allActionsSucceeded` for effect success. Empty
captured sequences complete successfully without invoking an operation.
Rust owns order, continuation and aggregate success. Bindings retain immutable
request and result values.
Hosts retain custom commands, permission guidance, logging and deadline exemptions.
Use the static `ActionRunner.runSequence` with a collection when host commands
and desktop requests share one sequence. The callback supplies the delivery for
each step and can use `runner.run` for desktop requests that need worker capacity
and a deadline.

## Coding

For original UTF-8 bytes, follow the [saved action JSON contract](../README.md#saved-action-json)
and use `ActionCodec` and `ActionResultCodec`. A generic Swift `Decoder` may consume
duplicate keys or alter numeric spelling before nested `Codable` validation. When a
Codable error comes from native validation, its underlying error is an
`ActionCodecError`. The original-byte codec exposes that error directly.

Swift `ActionRequest` and `ActionInput` compare and hash text by exact UTF-8 bytes.
`ActionRequest` stores an `ActionKind` and a typed optional `rawInput`.
Its direct initializer and convenience constructors keep draft inputs, including
raw whitespace, in identity. Use the kind's `makeAction` methods to validate a
draft before storing it. The `input` property normalizes its value.
Coding and planning also check that the input matches the kind. To inspect an input, match `request.kind` and
`request.rawInput`.

## Windowing

Import `WindowManagement` for window request values. Their API documentation is
owned by the [WindowManagement package](https://github.com/naviapps/window-management).

On macOS, `ActionRequest.toggleFocusedWindowFullScreen` requests the opposite of
the focused window's native full-screen state. It requires Accessibility and takes no input.
An automatic retry may undo the transition or affect a different window.

## Input Presentation

Swift `ActionTextInputKind.evaluate` and C
`desktop_actions_text_input_evaluate` share Rust's pure draft evaluator, including supplied Shortcut
catalogs and directory observations. The Swift directory lookup and C
`desktop_actions_text_input_evaluate_with_directory_lookup` receive the normalized folder path
at most once during evaluation. Drafts and saved payloads stay untouched.
The optional `DesktopActionsSwiftUI` product supplies standard controls and symbols;
hosts retain localized copy, loading state, picker commands and acceptance policy.
