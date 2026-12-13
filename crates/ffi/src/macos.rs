use crate::{DesktopActionsJson, invalid_data, invalid_input};
use desktop_actions::{ActionError, ActionResult, ErrorCode, ErrorSpec, Method, Permission};

/// Performs a window-placement or window-move Method on the macOS main thread.
/// Returns an owned ActionResult. A missing display has code `not-found`.
/// Other platforms return `unsupported-action` without resolving a window.
///
/// # Safety
/// Input must be readable for length bytes. The caller owns permission prompting,
/// application approval, and cancellation. This synchronous call may change a window.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_perform_focused_placement(
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe { perform_window_method(data, length, true) }
}

/// Performs a close, minimize, fullscreen toggle, placement, or move Method on the macOS
/// main thread. Returns an owned ActionResult. Other platforms return `unsupported-action`.
///
/// # Safety
/// Input must be readable for length bytes. The caller owns permission prompting,
/// application approval, and cancellation. This synchronous call may change a window.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_perform_focused_window(
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe { perform_window_method(data, length, false) }
}

unsafe fn perform_window_method(
    data: *const u8,
    length: usize,
    placement_only: bool,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            let method = serde_json::from_slice::<Method>(bytes).map_err(invalid_data)?;
            match method {
                Method::WindowPlacement { .. } | Method::WindowMove { .. } => {}
                Method::WindowClose {}
                | Method::WindowMinimize {}
                | Method::WindowToggleFullScreen {}
                    if !placement_only => {}
                _ => return Err(invalid_input()),
            }
            serde_json::to_vec(&execute(method)).map_err(invalid_data)
        })
    }
}

#[cfg(not(target_os = "macos"))]
fn execute(_: Method) -> ActionResult {
    failure(
        ErrorCode::UnsupportedAction,
        "This instruction requires macOS.",
        None,
    )
}

#[cfg(target_os = "macos")]
fn execute(method: Method) -> ActionResult {
    use FocusedWindowCommand::{Close, Minimize, ToggleFullScreen};
    use window_management_macos::{
        DisplayFallback, FocusedWindowCommand, move_focused_window, perform_focused_window_command,
        place_focused_window,
    };

    let Some(main) = objc2::MainThreadMarker::new() else {
        let operation = if matches!(
            method,
            Method::WindowPlacement { .. } | Method::WindowMove { .. }
        ) {
            "placement"
        } else {
            "operation"
        };
        return windowing_failure(format_args!(
            "native window {operation} requires the main thread"
        ));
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
    use window_management_macos::WindowPlacementError;

    let (operation, error) = match error {
        WindowPlacementError::ReadFrame(error) => ("readFrame", error),
        WindowPlacementError::SetFrame(error) => ("setFrame", error),
        WindowPlacementError::DisplayNotFound(_) => {
            return failure(ErrorCode::NotFound, "Window screen not found", None);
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

#[cfg(target_os = "macos")]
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

    fn call(
        entry: unsafe extern "C" fn(*const u8, usize) -> *mut DesktopActionsJson,
        input: &[u8],
    ) -> Box<DesktopActionsJson> {
        unsafe { Box::from_raw(entry(input.as_ptr(), input.len())) }
    }

    #[test]
    fn invalid_methods_cannot_dispatch() {
        for input in [
            b"null".as_slice(),
            br#"{"kind":"hide-frontmost-application"}"#,
        ] {
            assert_eq!(
                call(desktop_actions_macos_perform_focused_window, input).code,
                1
            );
        }
    }

    #[test]
    fn only_the_focused_window_entry_accepts_commands() {
        for kind in [
            "window-close",
            "window-minimize",
            "window-toggle-full-screen",
        ] {
            let input = format!(r#"{{"kind":"{kind}"}}"#);
            assert_eq!(
                call(
                    desktop_actions_macos_perform_focused_placement,
                    input.as_bytes()
                )
                .code,
                1
            );
            // A Rust test worker is off the main thread, so it cannot issue an OS request.
            let owner = call(
                desktop_actions_macos_perform_focused_window,
                input.as_bytes(),
            );
            assert_eq!(owner.code, 0);
            assert_eq!(
                serde_json::from_slice::<ActionResult>(&owner.data).unwrap(),
                if cfg!(target_os = "macos") {
                    failure(
                        ErrorCode::InternalError,
                        "Focused-window action failed: native window operation requires the main thread",
                        None,
                    )
                } else {
                    failure(
                        ErrorCode::UnsupportedAction,
                        "This instruction requires macOS.",
                        None,
                    )
                },
            );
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
