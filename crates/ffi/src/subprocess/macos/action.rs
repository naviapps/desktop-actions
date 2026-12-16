use super::{Capture, Control, Outcome, Request, Status};
use desktop_actions::{ActionError, ActionResult, ErrorCode, ErrorSpec, Method};

pub(in crate::subprocess) fn perform_step(
    control: Option<&Control>,
    method: Method,
    diagnostic: impl FnOnce(&str),
) -> ActionResult {
    let (request, failure): (_, fn(Option<Outcome>) -> ActionError) = match method {
        Method::AppleScript { source, .. } => (
            Request {
                executable: "/usr/bin/osascript".into(),
                arguments: vec!["-l".into(), "AppleScript".into(), "-e".into(), source],
                capture: Capture::AppleScriptError,
                maximum_output_bytes: 65_536,
                timeout_nanoseconds: None,
            },
            apple_script_failure,
        ),
        Method::ScreenCapture { arguments } => (
            Request {
                executable: "/usr/sbin/screencapture".into(),
                arguments,
                capture: Capture::None,
                maximum_output_bytes: 0,
                timeout_nanoseconds: None,
            },
            screen_capture_failure,
        ),
        _ => unreachable!("only subprocess methods are admitted"),
    };
    let outcome = control.and_then(|control| control.run(request));
    complete(outcome, failure, diagnostic)
}

fn complete(
    outcome: Option<Outcome>,
    failure: fn(Option<Outcome>) -> ActionError,
    diagnostic: impl FnOnce(&str),
) -> ActionResult {
    if let Some(Outcome {
        status: Status::Exited,
        termination_status: Some(0),
        ..
    }) = outcome
    {
        return ActionResult::success();
    }
    let cancelled = matches!(
        outcome.as_ref().map(|outcome| outcome.status),
        Some(Status::Cancelled)
    );
    let error = failure(outcome);
    if !cancelled {
        diagnostic(&error.spec().diagnostic_message);
    }
    ActionResult::failure(error)
}

fn apple_script_failure(outcome: Option<Outcome>) -> ActionError {
    match outcome {
        Some(Outcome {
            status: Status::Exited | Status::Signaled,
            error_number,
            ..
        }) => ActionError::apple_script_failure(error_number, None),
        _ => {
            ActionError::apple_script_failure(None, Some("AppleScript process could not complete"))
        }
    }
}

fn screen_capture_failure(outcome: Option<Outcome>) -> ActionError {
    let diagnostic_message = outcome
        .and_then(|outcome| outcome.termination_status)
        .map_or_else(String::new, |status| {
            format!("Screen capture failed with termination status {status}")
        });
    ActionError::new(ErrorSpec {
        code: ErrorCode::ScreenCaptureFailed,
        diagnostic_message,
        permission: None,
        apple_script_error_number: None,
        native_code: None,
    })
    .expect("screen capture diagnostic fields")
}

#[cfg(test)]
mod tests {
    use super::*;
    use desktop_actions::Permission;

    #[test]
    fn screen_capture_completion_reports_only_the_termination_status() {
        for (status, termination_status, expected_message, should_log) in [
            (Status::Exited, Some(0), None, false),
            (
                Status::Exited,
                Some(2),
                Some("Screen capture failed with termination status 2"),
                true,
            ),
            (
                Status::Signaled,
                Some(15),
                Some("Screen capture failed with termination status 15"),
                true,
            ),
            (
                Status::ExecutionFailed,
                None,
                Some("Screen capture failed"),
                true,
            ),
            (
                Status::Cancelled,
                None,
                Some("Screen capture failed"),
                false,
            ),
        ] {
            let mut log = None;
            let result = complete(
                Some(Outcome {
                    termination_status,
                    ..status.into()
                }),
                screen_capture_failure,
                |message| log = Some(message.to_owned()),
            );
            match result {
                ActionResult::Failure { error } => {
                    assert_eq!(error.spec().code, ErrorCode::ScreenCaptureFailed);
                    assert_eq!(
                        Some(error.spec().diagnostic_message.as_str()),
                        expected_message
                    );
                }
                _ => {
                    assert_eq!(result, ActionResult::success());
                    assert_eq!(expected_message, None);
                }
            }
            assert_eq!(log.as_deref(), expected_message.filter(|_| should_log));
        }
    }

    #[test]
    fn apple_script_automation_denial_retains_its_number_and_diagnostic() {
        let mut log = None;
        let ActionResult::Failure { error } = complete(
            Some(Outcome {
                termination_status: Some(1),
                error_number: Some(-1743),
                ..Status::Exited.into()
            }),
            apple_script_failure,
            |message| log = Some(message.to_owned()),
        ) else {
            panic!("expected a permission failure");
        };
        assert_eq!(error.spec().code, ErrorCode::PermissionDenied);
        assert_eq!(error.spec().permission, Some(Permission::Automation));
        assert_eq!(error.spec().apple_script_error_number, Some(-1743));
        assert_eq!(
            log.as_deref(),
            Some("Permission denied: automation (AppleScript error number -1743)")
        );
    }
}
