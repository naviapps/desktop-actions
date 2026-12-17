# Swift action model

Describe desktop actions, evaluate drafts and serialize requests.

## Overview

`DesktopActions` projects the shared Rust model into Swift. Use it when a host app
needs to display the action catalog, validate input and persist requests.

The core target includes:

- `ActionDescriptor`, `ActionInputForm`, `ActionTextInputKind` and `ActionTextInputEvaluation` for Rust-owned input forms and pure draft evaluation
- `ActionRequest`, `ActionKind`, and `ActionCategory` for supported actions and action-kind metadata
- `ActionInput`, `ActionInputShape`, `ActionInputDescriptor`, and
  `ActionInputParameter` for host-supplied values and input requirements
- `ActionKindCapabilities` and `ActionRetryBehavior` for conservative host-policy metadata
- `ActionPlatform` and `ActionKind.supportedPlatforms` for Rust-derived adapter availability
- `ActionCodec` for versioned JSON action envelopes

## Responsibility Boundary

The Rust core owns the action catalog, canonical identifiers, input descriptors,
capability metadata, JSON envelopes, strict action/input normalization, execution plans,
permission metadata, result validation/normalization, fallback progression and result reduction.
Reusable window request values and geometry
belong to the separate WindowManagement Rust core. The Swift facade supplies Codable
projections for requests and input metadata.

Use the [C and Rust inspection APIs](../README.md#inspect-an-action) for native
plans and permission requirements. Use the [C interface](../README.md#c) for
live macOS effects, [execution reports](../README.md#execution-reports) and
[bounded execution and sequences](../README.md#host-scheduling). Hosts own worker
scheduling, permission policy and persistence.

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

The macOS adapter resolves the letter for dedicated editing actions in the
current input layout at dispatch. Explicit shortcuts use an ANSI key code on
macOS and a USB HID usage on Windows. Windows Select All and Find send the
virtual key combinations Ctrl+A and Ctrl+F. The target application decides how
to handle Find. Consumer controls use Rust's separate `SystemKey` mapping for
macOS NX events and Windows media virtual keys. Unavailable brightness mappings
are explicit. Constructing an event does not prove that audio or display
hardware handles it.

Create an `ActionTextInputKind` for `.keyboardShortcut` and call `evaluate` with
the draft and target platform. Saved requests retain their shortcut strings.

## Coding

For original UTF-8 bytes, follow the [saved action JSON contract](../README.md#saved-action-json)
and use `ActionCodec`. A generic Swift `Decoder` may consume
duplicate keys or alter numeric spelling before nested `Codable` validation. When a
Codable error comes from native validation, its underlying error is an
`ActionCodecError`. The original-byte codec exposes that error directly.

Swift `ActionRequest` and `ActionInput` compare and hash text by exact UTF-8 bytes.
`ActionRequest` stores an `ActionKind` and a typed optional `rawInput`.
Its direct initializer and convenience constructors keep draft inputs, including
raw whitespace, in identity. Use the kind's `makeAction` methods to validate a
draft before storing it. The `input` property normalizes its value.
The codec checks that the input matches the kind. To inspect an input, match
`request.kind` and `request.rawInput`.

Hosts that validate several requests in their own Rust boundary can encode
`requests.map(\.validationInput)` and validate the bare requests there. The
projection retains unnormalized string inputs so the validator can report invalid
requests. Use `ActionCodec` for saved actions.

## Windowing

Construct a placement or movement request with `ActionCodec.decodeRequest` and
a bare action payload. Use `ActionCodec.decodeInput` for tagged inputs.

```swift
import DesktopActions
import Foundation

let json = #"{"kind":"action.window.placement","input":{"placement":{"kind":"fill"}}}"#
let action = try ActionCodec.decodeRequest(Data(json.utf8))
```

Both request types use `ActionInput.window`. The `WindowActionInput.shape`
property identifies the input as `.windowPlacement` or `.windowMove`.
Use `decode(_:)` with a host-defined `Decodable` type to read fields from the
payload normalized by the WindowManagement Rust core.

On macOS, `ActionRequest.toggleFocusedWindowFullScreen` requests the opposite of
the focused window's native full-screen state. It requires Accessibility and takes no input.
An automatic retry may undo the transition or affect a different window.

## Input Presentation

Swift `ActionTextInputKind.evaluate` and C
`desktop_actions_text_input_evaluate` share Rust's pure draft evaluator, including supplied Shortcut
catalogs and directory observations. The Swift directory lookup and C
`desktop_actions_text_input_evaluate_with_directory_lookup` receive the normalized folder path
at most once during evaluation. Drafts and saved payloads stay untouched.
Hosts supply controls and symbols alongside localized copy, loading state and picker commands.
