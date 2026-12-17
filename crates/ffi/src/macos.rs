use crate::run::DesktopActionsActionRun;
use desktop_actions_macos::DispatchError;
use std::ffi::c_void;

/// A same-thread cancellation check for keyboard, workspace and application dispatch. Return
/// 1 to proceed. The check must not dispatch another key step because it can
/// hold the posting lock.
pub type DesktopActionsCancellationCheck =
    Option<unsafe extern "C" fn(context: *const c_void) -> u8>;

/// Borrows a failure message only for this call. A warning has value one.
pub type DesktopActionsNativeDiagnostic = Option<
    unsafe extern "C" fn(context: *mut c_void, warning: u32, message: *const u8, length: usize),
>;

/// Performs the outstanding macOS keyboard, focused-window, workspace or frontmost application
/// instruction once. Editing keys, focused-window, workspace and frontmost application
/// instructions require the main thread. Keyboard, workspace and application control steps
/// require a check. A rejecting check stages a failure without requesting the native effect.
/// Zero means the native outcome is ready to record. One means an invalid,
/// stale, or repeated claim. Two means the OS is unsupported or the step
/// requires the main thread, with the instruction still outstanding.
///
/// # Safety
/// The run must be live. Call after permission and host approval for this step.
/// Supplied callbacks and context must be valid for this call. Nothing is
/// retained. Callbacks run without the run lock. Do not destroy the run during
/// this synchronous operation or its callbacks.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_perform_step(
    run: *const DesktopActionsActionRun,
    id: u64,
    context: *mut c_void,
    check: DesktopActionsCancellationCheck,
    diagnostic: DesktopActionsNativeDiagnostic,
) -> u32 {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return 1;
    };
    let check = check.map(|check| move || unsafe { check(context.cast_const()) == 1 });
    let check = check.as_ref().map(|check| check as &dyn Fn() -> bool);
    let report = |warning: bool, message: &str| {
        if let Some(diagnostic) = diagnostic {
            unsafe { diagnostic(context, u32::from(warning), message.as_ptr(), message.len()) };
        }
    };
    match run.0.perform_step(id, check, report) {
        Ok(()) => 0,
        Err(DispatchError::InvalidStep | DispatchError::Cancelled) => 1,
        Err(DispatchError::Unavailable(_)) => 2,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    use crate::run::{desktop_actions_run_create, desktop_actions_run_next};

    fn run(steps: &[u8]) -> Box<DesktopActionsActionRun> {
        let owner = unsafe { desktop_actions_run_create(steps.as_ptr(), steps.len(), 0, 1) };
        assert!(!owner.is_null());
        unsafe { Box::from_raw(owner) }
    }

    type Diagnostic = Option<(bool, String)>;

    fn dispatch(run: &DesktopActionsActionRun, id: u64) -> (u32, Diagnostic) {
        unsafe extern "C" fn reject(_: *const c_void) -> u8 {
            0
        }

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
            desktop_actions_macos_perform_step(
                run,
                id,
                (&raw mut diagnostic).cast(),
                Some(reject),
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
    fn prepared_main_thread_methods_remain_claimed_when_dispatch_cannot_run() {
        for (method, reason) in [
            (
                r#"{"kind":"window-toggle-full-screen"}"#,
                "native window operation requires the main thread",
            ),
            (
                r#"{"kind":"window-placement","request":{"placement":{"kind":"fill"}}}"#,
                "native window placement requires the main thread",
            ),
            (
                r#"{"kind":"window-move","request":{"direction":"next"}}"#,
                "native window placement requires the main thread",
            ),
            (
                r#"{"kind":"macos-editing-key","letter":99,"shift":false}"#,
                "Native editing shortcut requires the main thread",
            ),
            (
                r#"{"kind":"open-url","value":"https://example.com/"}"#,
                "native workspace operation requires the main thread",
            ),
            (
                r#"{"kind":"open-folder","value":"/fixture"}"#,
                "native workspace operation requires the main thread",
            ),
            (
                r#"{"kind":"run-shortcut","value":"Example"}"#,
                "native workspace operation requires the main thread",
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
                                reason.into()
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
    fn rejected_keyboard_step_stages_a_recordable_failure() {
        use crate::run::{desktop_actions_run_record, desktop_actions_run_report};

        let run = run(br#"[{"method":{"kind":"key-event","keyCode":0,"modifiers":0}}]"#);
        claim(&run);
        assert_eq!(
            dispatch(&run, 1),
            (0, Some((false, "Failed to post key stroke event".into())))
        );
        assert_eq!(dispatch(&run, 1), (1, None));
        assert_eq!(
            unsafe { desktop_actions_run_record(&*run, 1, std::ptr::null(), 0, 0.5, 1) },
            0
        );
        let report = unsafe { Box::from_raw(desktop_actions_run_report(&*run)) };
        let report: serde_json::Value = serde_json::from_slice(&report.data).unwrap();
        let first = &report["outcome"]["attempts"][0];
        assert_eq!(first["durationSeconds"], 0.5);
        assert_eq!(first["result"]["error"]["code"], "internal-error");
    }
}
