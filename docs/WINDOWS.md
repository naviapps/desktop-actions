# Windows execution and acceptance

See the [SDK overview](../README.md) for package installation,
[platform boundaries](../README.md#platform-boundaries) for shared semantics, and
[development and validation](../README.md#development-and-validation) for local build commands.

## Windows execution

Use `desktop_actions::Plan::for_action(&action, Platform::Windows)` to inspect
Windows instructions and fallback roles without querying OS state or opening a
native worker.

On Windows 11, Show Desktop uses the documented
[`IShellDispatch4::ToggleDesktop`](https://learn.microsoft.com/en-us/windows/win32/shell/ishelldispatch4-toggledesktop)
operation from an owned STA worker. The shell owns hiding and restoring its windows;
the SDK neither synthesizes a desktop shortcut nor maintains a second window list.
An accepted COM request does not itself prove that the shell completed the transition.
Do not use a window's minimized flag as a Shell completion signal, or automatically
retry a toggle whose visible outcome is unknown: another toggle can reverse an
accepted operation. Rapid hide/restore requests with animations enabled can
leave the window hidden.
The isolated Windows acceptance fixture requests three hide/restore cycles at a
one-second interaction cadence with the guest's existing animation settings.
It records accepted requests, observed window state and foreground transitions.
Restoration can still time out at this cadence. The fixture records the timeout
before recovering its own window and fails the check.

`showWindowOverview` opens Mission Control on macOS and Task View on Windows.
`switchToNextVirtualDesktop` and `switchToPreviousVirtualDesktop` switch existing
virtual desktops (Spaces on macOS). `missionControlAppExpose` remains a macOS-only
Mission Control operation. On Windows, overview, desktop navigation and Notification
Center use the documented Windows-key shortcuts; Notification Center opens notifications
and the calendar. They run through the same held-key checks and partial-input recovery
as other keyboard actions.
See [Microsoft's keyboard shortcuts](https://support.microsoft.com/en-us/accessibility/windows/keyboard-shortcuts-in-windows).
An accepted input batch does not prove that Windows policy or another application
allowed the shell operation. No virtual desktop is created implicitly.

Full-screen capture sends Win+PrintScreen and lets Windows save the image in its
configured Screenshots known folder. Selection capture opens the system Snipping
Tool picker with Win+Shift+S; the user chooses a mode and completes or cancels it.
The SDK does not change clipboard, capture, notification or save preferences, and
an accepted shortcut does not prove that a file was saved or a selection completed.
See [Microsoft's print-screen guide](https://support.microsoft.com/en-us/windows/keyboard-shortcut-for-print-screen-601210c0-b3a9-7b58-bc40-bae4dcf5f108)
and [Snipping Tool guide](https://support.microsoft.com/en-us/windows/apps/use-snipping-tool-to-capture-screenshots).

Session lock uses the native `LockWorkStation` request without synthetic input,
changing security settings or introducing a keyboard fallback. It requires an
interactive caller; success means the asynchronous request was accepted, rather
than proof that the session locked. Automated fixtures never invoke lock or sleep.
See [Microsoft's session-lock contract](https://learn.microsoft.com/en-us/windows/win32/api/winuser/nf-winuser-lockworkstation).

The specific interactive window-capture action remains unavailable: opening a
picker in its previous mode or capturing the current window would not guarantee
the requested user-selected window semantics. The packaged-app Snipping Tool
callback protocol requires host app identity and is not an unpackaged SDK effect.

The Rust executor posts physical shortcuts with scan codes, uses Windows editing/media virtual keys, opens
URLs/folders, launches explicit absolute `.exe` paths and delegates window control
to WindowManagement. The input-free `action.editing.select-all` and
`action.editing.find-in-app` use Ctrl+A and Ctrl+F through the editing virtual-key
route. The target app decides how it handles Find. For an explicit keyboard
shortcut, the plan carries the prepared HID usage and modifier bits. The executor
maps the usage to a scan code, including the extended-key flag when required.
`closeForegroundWindow` requests an ordinary close on the captured
foreground window, rechecking its native handle/process/thread identity before the
request. The application may prompt to save, refuse or close asynchronously; an accepted
request confirms neither closure nor saved data. Closing one window never requests
process termination. `quitFrontmostApplication` requests application-wide graceful
termination on macOS and has no Windows plan. Unsupported operations report
`UnsupportedAction`; no forced-termination fallback is provided.

Input transactions do not release modifiers that were already down. Conflicting
held modifiers and an already-held main key are rejected before insertion. Partial
insertion attempts to release only keys pressed by the accepted prefix; a failed
release is reported explicitly. State/focus checks are best effort and cannot make
input atomic with another application's privilege or foreground changes. Successful
insertion is not a claim that a target application performed the intended command.

Rust hosts can use `ForegroundTarget::capture()` before queuing execution. Use
`ForegroundTarget::capture_for_process(pid)` when a preceding native event supplies
an expected foreground process ID. Capture requires a live process with an executable
identifier and the same foreground window before and after the process lookup.
`ForegroundTarget::executable()` gives hosts the captured executable path for rule
selection. Queue the target and call its `execute` method to apply an action.

Hosts with their own snapshots can use
`desktop_actions_windows::execute_for_target(action, cancelled, application, window)`.
The snapshot must include its nonzero process creation token and executable identifier,
and its PID must match the captured `WindowIdentity`. Both entry points check
the exact foreground HWND, PID and thread together with the recorded process creation
and executable identity before native effects, including after its input-lock and shell
worker waits. Window operations use that captured identity. A changed or incomplete
target returns a report with `NativeFailed`. Cancellation returns `None`.
`execute` selects the
current foreground window at execution time. Hosts own intentional target transitions between actions,
including those caused by launching an application, opening a URL or minimizing a window.
These checks remain best effort: Windows input insertion cannot be made atomic with
another application's foreground changes, and recovery still releases owned partial
input even if focus has changed.

Shell operations initialize an owned STA thread rather than changing the caller's
COM apartment. Launching an application does not invoke a shell or concatenate
arguments. Native worker acknowledgement may wait for a foreign window or shell
extension.

Hosts retain draft input for editing. Request construction and codecs normalize
text and placement values in Rust. Persisted requests use canonical values. Executable
URL validation uses the shared Rust URL parser before either platform performs a workspace effect.
Directly decoded/custom native plans pass through the same executable-value boundary.
The Windows desktop fixture uses owned processes, folder windows and a unique
per-user test URI association; cleanup removes its registration and test resources.
Media-device effects and protected/elevated targets require separate native coverage.

Executable URLs use one canonical representation across platforms; storage retains
the original trimmed input. HTTP URLs require an explicit authority and reject
embedded controls or backslash repair.

## Windows CI and owned acceptance

Public GitHub Actions checks Rust on Windows x64. The maintainer
[distribution workflow](../README.md#distribution-verification) builds and attests
the x64 Rust desktop fixture. To execute
live input and shell effects or test x64 emulation, use an owned graphical worker.

Run the same acceptance on an owned worker from a clean DesktopActions
checkout. Install the host-native Rust version from [`rust-toolchain.toml`](../rust-toolchain.toml),
and Visual Studio C++ tools for the x64 target. On an ARM64 host, follow the
[Windows on Arm setup](https://github.com/naviapps/sdk-tooling#windows-on-arm).
The [SDK Tooling task](../mise.toml) uses the revision in
[`sdk-tooling.toml`](../sdk-tooling.toml) and requires mise 2026.10.15 or later.
The command without `--desktop` runs locked Rust x64 tests and Clippy and builds
the desktop controller and target using the same workspace lock. Add `--desktop`
only when the desktop belongs to the acceptance fixture. The Rust controller
exercises the public SDK against a separate x64 Win32 target with a native edit
control.
For desktop validation through a VM, run the fixture as one guest command and
collect its logs after it exits.

```powershell
mise trust mise.toml
mise install python uv
rustup target add x86_64-pc-windows-msvc
mise run sdk-tooling -- windows-rust --desktop
```

Acceptance builds a shallow checkout of the selected commit and records its
source, tool inputs and x64 executable hashes. The receipt's `gitSources`
records the verified Cargo Git package revisions. VM Runner verifies captured
Git sources while preparing the guest's local mirrors.
Set `VM_RUNNER_ARTIFACTS_DIR` to a private artifact directory to retain local
results. Each new `desktop-actions-windows-*` directory contains
`desktop-actions-windows.json`. An owned desktop run also records its results
in `desktop/result.json` and includes the report and its SHA-256 in the receipt's
`desktopFixture` field.
