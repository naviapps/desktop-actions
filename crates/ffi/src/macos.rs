use crate::run::{DesktopActionsActionRun, WindowClaimError};
#[cfg(target_os = "macos")]
use desktop_actions::Method;
use desktop_actions::{ActionError, ActionResult, ErrorCode, ErrorSpec, Permission};
use std::ffi::c_void;

/// Borrows a failure message only for this call. A warning has value one.
pub type DesktopActionsWindowDiagnostic = Option<
    unsafe extern "C" fn(context: *mut c_void, warning: u32, message: *const u8, length: usize),
>;

/// Performs the outstanding focused-window instruction once on the macOS main
/// thread. Zero means the native outcome is ready to record. One means an
/// invalid, stale, or repeated claim. Two means an off-main call or unsupported
/// OS, with the instruction still outstanding.
///
/// # Safety
/// The run must be live. Call after permission and host approval for this step.
/// The optional callback and context must be valid for this call. Nothing is
/// retained. The callback runs without the run lock. Do not destroy the run
/// during this synchronous operation or its callback.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_perform_focused_window(
    run: *const DesktopActionsActionRun,
    id: u64,
    context: *mut c_void,
    diagnostic: DesktopActionsWindowDiagnostic,
) -> u32 {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return 1;
    };
    #[cfg(target_os = "macos")]
    let main = objc2::MainThreadMarker::new();
    #[cfg(target_os = "macos")]
    let can_dispatch = main.is_some();
    #[cfg(not(target_os = "macos"))]
    let can_dispatch = false;
    let report = |result: &ActionResult| {
        if let (Some(diagnostic), ActionResult::Failure { error }) = (diagnostic, result) {
            let error = error.spec();
            let message = error.diagnostic_message.as_bytes();
            unsafe {
                diagnostic(
                    context,
                    u32::from(error.code == ErrorCode::PermissionDenied),
                    message.as_ptr(),
                    message.len(),
                );
            }
        }
    };
    let method = match run.take_focused_window(id, can_dispatch) {
        Ok(method) => method,
        Err(WindowClaimError::InvalidStep) => return 1,
        Err(WindowClaimError::WrongThread { placement }) => {
            let result = if cfg!(target_os = "macos") {
                let kind = if placement { "placement" } else { "operation" };
                windowing_failure(format_args!(
                    "native window {kind} requires the main thread"
                ))
            } else {
                failure(
                    ErrorCode::UnsupportedAction,
                    "This instruction requires macOS.",
                    None,
                )
            };
            report(&result);
            return 2;
        }
    };
    #[cfg(target_os = "macos")]
    let result = execute(main.expect("dispatch requires the main thread"), method);
    #[cfg(not(target_os = "macos"))]
    let result = {
        let _ = method;
        failure(
            ErrorCode::UnsupportedAction,
            "This instruction requires macOS.",
            None,
        )
    };
    report(&result);
    run.finish_focused_window(result);
    0
}

#[cfg(target_os = "macos")]
fn execute(main: objc2::MainThreadMarker, method: Method) -> ActionResult {
    use FocusedWindowCommand::{Close, Minimize, ToggleFullScreen};
    use window_management_macos::{
        DisplayFallback, FocusedWindowCommand, move_focused_window, perform_focused_window_command,
        place_focused_window,
    };

    let command = |command, operation| {
        perform_focused_window_command(main, command)
            .map_err(|error| map_accessibility_error(operation, error))
    };
    match method {
        Method::WindowPlacement { request } => {
            place_focused_window(main, request, DisplayFallback::None).map_err(map_placement_error)
        }
        Method::WindowMove { request } => {
            move_focused_window(main, request, DisplayFallback::None).map_err(map_placement_error)
        }
        Method::WindowClose {} => command(Close, "requestClose"),
        Method::WindowMinimize {} => command(Minimize, "setMinimized"),
        Method::WindowToggleFullScreen {} => command(ToggleFullScreen, "setFullScreen"),
        _ => unreachable!("only focused window methods are admitted"),
    }
    .map_or_else(|error| error, |()| ActionResult::success())
}

#[cfg(target_os = "macos")]
fn map_placement_error(error: window_management_macos::WindowPlacementError) -> ActionResult {
    use window_management::DisplayTarget;
    use window_management_macos::WindowPlacementError;

    let (operation, error) = match error {
        WindowPlacementError::ReadFrame(error) => ("readFrame", error),
        WindowPlacementError::SetFrame(error) => ("setFrame", error),
        WindowPlacementError::DisplayNotFound(target) => {
            let screen = match target {
                DisplayTarget::Main {} => "main".into(),
                DisplayTarget::ContainingWindow {} => "containingWindow".into(),
                DisplayTarget::Point { x, y } => format!("point(({x:?}, {y:?}))"),
                DisplayTarget::DisplayIdentifier { display_identifier } => {
                    format!("displayIdentifier({display_identifier})")
                }
                DisplayTarget::OrderedIndex { ordered_index } => {
                    format!("orderedIndex({ordered_index})")
                }
            };
            return failure(
                ErrorCode::NotFound,
                format!("Window screen not found: {screen}"),
                None,
            );
        }
    };
    map_accessibility_error(operation, error)
}

#[cfg(target_os = "macos")]
fn map_accessibility_error(
    operation: &str,
    error: window_management_macos::AccessibilityError,
) -> ActionResult {
    use desktop_actions::SkipReason;
    use window_management_macos::AccessibilityError;

    match error {
        AccessibilityError::AccessibilityNotTrusted => failure(
            ErrorCode::PermissionDenied,
            "",
            Some(Permission::Accessibility),
        ),
        AccessibilityError::ApplicationUnavailable | AccessibilityError::WindowUnavailable => {
            ActionResult::Skipped {
                skip_reason: SkipReason::NoFocusedWindow,
            }
        }
        AccessibilityError::InvalidAccessibilityValue => windowing_failure(format_args!(
            "invalid Accessibility window value during {operation}"
        )),
        AccessibilityError::UnsupportedOperation => windowing_failure(format_args!(
            "unsupported Accessibility window operation: {operation}"
        )),
        AccessibilityError::Native(status) => windowing_failure(format_args!(
            "Accessibility window operation failed: {operation}: {}",
            accessibility_status(status)
        )),
    }
}

fn windowing_failure(reason: impl std::fmt::Display) -> ActionResult {
    failure(
        ErrorCode::InternalError,
        format!("Focused-window action failed: {reason}"),
        None,
    )
}

fn failure(
    code: ErrorCode,
    message: impl Into<String>,
    permission: Option<Permission>,
) -> ActionResult {
    ActionResult::failure(
        ActionError::new(ErrorSpec {
            code,
            diagnostic_message: message.into(),
            permission,
            apple_script_error_number: None,
            native_code: None,
        })
        .expect("valid focused-window error"),
    )
}

#[cfg(target_os = "macos")]
fn accessibility_status(status: objc2_application_services::AXError) -> &'static str {
    use objc2_application_services::AXError;

    match status {
        AXError::Success => "unexpectedSuccess",
        AXError::Failure => "failure",
        AXError::IllegalArgument => "illegalArgument",
        AXError::InvalidUIElement => "invalidUIElement",
        AXError::InvalidUIElementObserver => "invalidUIElementObserver",
        AXError::CannotComplete => "cannotComplete",
        AXError::AttributeUnsupported => "attributeUnsupported",
        AXError::ActionUnsupported => "actionUnsupported",
        AXError::NotificationUnsupported => "notificationUnsupported",
        AXError::NotImplemented => "notImplemented",
        AXError::NotificationAlreadyRegistered => "notificationAlreadyRegistered",
        AXError::NotificationNotRegistered => "notificationNotRegistered",
        AXError::APIDisabled => "apiDisabled",
        AXError::NoValue => "noValue",
        AXError::ParameterizedAttributeUnsupported => "parameterizedAttributeUnsupported",
        AXError::NotEnoughPrecision => "notEnoughPrecision",
        _ => "unrecognizedAXError",
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    use crate::run::{
        desktop_actions_run_create, desktop_actions_run_next, desktop_actions_run_record,
        desktop_actions_run_report,
    };

    fn run(steps: &[u8]) -> Box<DesktopActionsActionRun> {
        let owner = unsafe { desktop_actions_run_create(steps.as_ptr(), steps.len(), 0, 1) };
        assert!(!owner.is_null());
        unsafe { Box::from_raw(owner) }
    }

    type Diagnostic = Option<(bool, String)>;

    fn dispatch(run: &DesktopActionsActionRun, id: u64) -> (u32, Diagnostic) {
        unsafe extern "C" fn copy(
            context: *mut c_void,
            warning: u32,
            message: *const u8,
            length: usize,
        ) {
            let bytes = unsafe { std::slice::from_raw_parts(message, length) };
            *unsafe { &mut *context.cast::<Diagnostic>() } =
                Some((warning != 0, String::from_utf8(bytes.to_vec()).unwrap()));
        }
        // Tests run off the main thread and cannot issue a macOS window request.
        let mut diagnostic = None;
        let status = unsafe {
            desktop_actions_macos_perform_focused_window(
                run,
                id,
                (&raw mut diagnostic).cast(),
                Some(copy),
            )
        };
        (status, diagnostic)
    }

    fn claim(run: &DesktopActionsActionRun) {
        let step = unsafe { Box::from_raw(desktop_actions_run_next(run)) };
        assert_eq!(step.code, 0);
    }

    #[test]
    fn current_claim_keeps_its_window_instruction_until_dispatch_or_record() {
        let run = run(br#"[{"method":{"kind":"window-close"}},
                           {"method":{"kind":"window-minimize"},"isFallback":true},
                           {"method":{"kind":"hide-frontmost-application"},"isFallback":true}]"#);
        let skipped = br#"{"status":"skipped","skipReason":"no-focused-window"}"#;
        let record = |id, duration| unsafe {
            desktop_actions_run_record(&*run, id, skipped.as_ptr(), skipped.len(), duration, 1)
        };
        let record_native = |id, duration| unsafe {
            desktop_actions_run_record(&*run, id, std::ptr::null(), 0, duration, 1)
        };

        assert_eq!(dispatch(&run, 1), (1, None));
        claim(&run);
        assert_eq!(dispatch(&run, 2), (1, None));
        assert_eq!(record(1, -1.0), 1);
        assert_eq!(record_native(1, 0.0), 1);
        assert_eq!(dispatch(&run, 1).0, 2);
        // Consume the exact method without invoking a native effect.
        assert!(matches!(
            run.take_focused_window(1, true),
            Ok(desktop_actions::Method::WindowClose {})
        ));
        assert_eq!(dispatch(&run, 1), (1, None));
        assert_eq!(record(1, 0.0), 1);
        assert_eq!(record_native(1, 0.0), 1);
        run.finish_focused_window(ActionResult::Skipped {
            skip_reason: desktop_actions::SkipReason::NoFocusedWindow,
        });
        assert_eq!(record(1, 0.5), 1);
        assert_eq!(record_native(2, 0.5), 1);
        assert_eq!(record_native(1, -1.0), 1);
        assert_eq!(record_native(1, 0.5), 0);
        assert_eq!(record_native(1, 0.5), 1);
        claim(&run);
        assert_eq!(dispatch(&run, 1), (1, None));
        assert_eq!(dispatch(&run, 2).0, 2);
        // Recording a host result without dispatching drops the pending method.
        assert_eq!(record(2, 0.0), 0);
        assert_eq!(dispatch(&run, 2), (1, None));
        claim(&run);
        assert_eq!(dispatch(&run, 3), (1, None));
        assert_eq!(record(3, 0.0), 0);
        let report = unsafe { Box::from_raw(desktop_actions_run_report(&*run)) };
        let report: serde_json::Value = serde_json::from_slice(&report.data).unwrap();
        let first = &report["outcome"]["attempts"][0];
        assert_eq!(first["durationSeconds"], 0.5);
        assert_eq!(first["result"]["skipReason"], "no-focused-window");
    }

    #[test]
    fn prepared_window_commands_remain_claimed_when_dispatch_cannot_run() {
        for (method, operation) in [
            (r#"{"kind":"window-toggle-full-screen"}"#, "operation"),
            (
                r#"{"kind":"window-placement","request":{"placement":{"kind":"fill"}}}"#,
                "placement",
            ),
            (
                r#"{"kind":"window-move","request":{"direction":"next"}}"#,
                "placement",
            ),
        ] {
            let steps = format!(r#"[{{"method":{method}}}]"#);
            let run = run(steps.as_bytes());
            claim(&run);
            for _ in 0..2 {
                assert_eq!(
                    dispatch(&run, 1),
                    (
                        2,
                        Some((
                            false,
                            if cfg!(target_os = "macos") {
                                format!(
                                    "Focused-window action failed: native window {operation} requires the main thread"
                                )
                            } else {
                                "This instruction requires macOS.".into()
                            }
                        ))
                    ),
                );
            }
        }
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn placement_failures_retain_result_categories_and_native_operation() {
        use desktop_actions::SkipReason;
        use objc2_application_services::AXError;
        use window_management_macos::{AccessibilityError, WindowPlacementError};

        assert_eq!(
            map_placement_error(WindowPlacementError::ReadFrame(
                AccessibilityError::AccessibilityNotTrusted
            )),
            failure(
                ErrorCode::PermissionDenied,
                "",
                Some(Permission::Accessibility)
            )
        );
        assert_eq!(
            map_placement_error(WindowPlacementError::SetFrame(
                AccessibilityError::WindowUnavailable
            )),
            ActionResult::Skipped {
                skip_reason: SkipReason::NoFocusedWindow
            }
        );
        assert_eq!(
            map_placement_error(WindowPlacementError::ReadFrame(
                AccessibilityError::InvalidAccessibilityValue
            )),
            failure(
                ErrorCode::InternalError,
                "Focused-window action failed: invalid Accessibility window value during readFrame",
                None
            )
        );
        assert_eq!(
            map_placement_error(WindowPlacementError::SetFrame(AccessibilityError::Native(
                AXError::AttributeUnsupported
            ))),
            failure(
                ErrorCode::InternalError,
                "Focused-window action failed: Accessibility window operation failed: setFrame: attributeUnsupported",
                None
            )
        );
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn command_failures_retain_result_categories_and_operation() {
        use desktop_actions::SkipReason;
        use objc2_application_services::AXError;
        use window_management_macos::AccessibilityError;

        for operation in ["requestClose", "setMinimized", "setFullScreen"] {
            assert_eq!(
                map_accessibility_error(operation, AccessibilityError::AccessibilityNotTrusted),
                failure(
                    ErrorCode::PermissionDenied,
                    "",
                    Some(Permission::Accessibility)
                ),
            );
            assert_eq!(
                map_accessibility_error(operation, AccessibilityError::ApplicationUnavailable),
                ActionResult::Skipped {
                    skip_reason: SkipReason::NoFocusedWindow
                },
            );
            assert_eq!(
                map_accessibility_error(operation, AccessibilityError::UnsupportedOperation),
                windowing_failure(format_args!(
                    "unsupported Accessibility window operation: {operation}"
                )),
            );
            assert_eq!(
                map_accessibility_error(operation, AccessibilityError::InvalidAccessibilityValue),
                windowing_failure(format_args!(
                    "invalid Accessibility window value during {operation}"
                )),
            );
            assert_eq!(
                map_accessibility_error(
                    operation,
                    AccessibilityError::Native(AXError::CannotComplete)
                ),
                windowing_failure(format_args!(
                    "Accessibility window operation failed: {operation}: cannotComplete"
                )),
            );
        }
    }
}
