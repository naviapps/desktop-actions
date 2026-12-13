use crate::DesktopActionsJson;
use desktop_actions::{ActionExecution, ActionRequest, ActionResult, Method, PermissionHint, Step};
use serde::{Serialize, Serializer};
use std::sync::Mutex;

/// Owned plan and result reducer. No native effects or callbacks occur under its lock.
pub struct DesktopActionsActionRun(Mutex<ActionExecution>);

/// Platform 0 selects macOS and 1 selects Windows.
///
/// # Safety
/// Input is readable for length bytes. Kind 0 is a raw action, 1 is an array of
/// plan steps. Invalid actions become an invalid-input instruction, with no effects.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_create(
    data: *const u8,
    length: usize,
    target: u32,
    kind: u32,
) -> *mut DesktopActionsActionRun {
    let Some(platform) = crate::platform(target) else {
        return std::ptr::null_mut();
    };
    let Some(bytes) = (unsafe { crate::input_bytes(data, length) }) else {
        return std::ptr::null_mut();
    };
    let run = match kind {
        0 => match ActionRequest::decode(bytes) {
            Ok(action) => ActionExecution::for_action(&action, platform),
            Err(error) => {
                let steps = vec![Step {
                    method: Method::InvalidInput {
                        message: error.message,
                    },
                    is_fallback: false,
                }];
                ActionExecution::from_steps(steps, platform)
            }
        },
        1 => match serde_json::from_slice::<Vec<Step>>(bytes) {
            Ok(steps) => ActionExecution::from_steps(steps, platform),
            Err(_) => return std::ptr::null_mut(),
        },
        _ => return std::ptr::null_mut(),
    };
    Box::into_raw(Box::new(DesktopActionsActionRun(Mutex::new(run))))
}
/// # Safety
/// Run must be live. The returned owner contains JSON null at completion or an
/// object with id and step. Claiming another step before recording the current one fails.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_next(
    run: *const DesktopActionsActionRun,
) -> *mut DesktopActionsJson {
    unsafe { next_step(run, false) }
}
/// # Safety
/// Run must be live. Claims a step like desktop_actions_run_next, adding ordered
/// requiredPermissions and macosSyntheticKeyEventsOnly to its object. The latter
/// classifies the complete prepared macOS plan, including fallbacks. A dedicated
/// macOS editing action also supplies a lowercase ASCII macosEditingLetter.
/// Completion and errors have the same shape as desktop_actions_run_next.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_next_with_permissions(
    run: *const DesktopActionsActionRun,
) -> *mut DesktopActionsJson {
    unsafe { next_step(run, true) }
}
unsafe fn next_step(
    run: *const DesktopActionsActionRun,
    include_permissions: bool,
) -> *mut DesktopActionsJson {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return DesktopActionsJson::invalid();
    };
    struct Permissions(&'static [PermissionHint]);
    impl Serialize for Permissions {
        fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
            serializer.collect_seq(self.0.iter().map(|hint| hint.permission))
        }
    }
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Next {
        id: u64,
        step: Step,
        #[serde(skip_serializing_if = "Option::is_none")]
        required_permissions: Option<Permissions>,
        #[serde(skip_serializing_if = "Option::is_none")]
        macos_editing_letter: Option<u8>,
        #[serde(skip_serializing_if = "Option::is_none")]
        macos_synthetic_key_events_only: Option<bool>,
    }
    let mut state = run.0.lock().unwrap_or_else(|e| e.into_inner());
    let Ok(step) = state.next_step() else {
        return DesktopActionsJson::invalid();
    };
    let next = step.map(|(id, step)| Next {
        id,
        required_permissions: include_permissions.then(|| {
            Permissions(
                state
                    .pending_permission_hints()
                    .expect("native step claimed"),
            )
        }),
        macos_editing_letter: state.macos_editing_letter().filter(|_| include_permissions),
        macos_synthetic_key_events_only: include_permissions
            .then(|| state.macos_synthetic_key_events_only()),
        step,
    });
    drop(state);
    DesktopActionsJson::result(Ok(serde_json::to_vec(&next).expect("native step")))
}
/// # Safety
/// Run and result bytes must be live. Zero means accepted; one means invalid input
/// or sequence. Failed records leave the outstanding step unchanged.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_record(
    run: *const DesktopActionsActionRun,
    id: u64,
    data: *const u8,
    length: usize,
    duration_seconds: f64,
    has_duration: u32,
) -> u32 {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return 1;
    };
    if has_duration > 1 {
        return 1;
    }
    let Some(bytes) = (unsafe { crate::input_bytes(data, length) }) else {
        return 1;
    };
    let Ok(result) = serde_json::from_slice::<ActionResult>(bytes) else {
        return 1;
    };
    let duration = (has_duration == 1).then_some(duration_seconds);
    u32::from(
        run.0
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .record(id, result, duration)
            .is_err(),
    )
}
/// # Safety
/// Run must be live. A completed report owns its outcome and callback metadata;
/// reporting before completion fails. No callback is invoked by this function.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_report(
    run: *const DesktopActionsActionRun,
) -> *mut DesktopActionsJson {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return DesktopActionsJson::invalid();
    };
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Report<'a> {
        outcome: &'a desktop_actions::ActionExecutionReport,
        notify_automation_denied: bool,
        #[serde(skip_serializing_if = "Option::is_none")]
        automation_error_number: Option<i64>,
    }
    let state = run.0.lock().unwrap_or_else(|e| e.into_inner());
    let (Ok(outcome), Ok(denial)) = (state.report_ref(), state.automation_denial()) else {
        return DesktopActionsJson::invalid();
    };
    DesktopActionsJson::result(Ok(serde_json::to_vec(&Report {
        outcome,
        notify_automation_denied: denial.is_some(),
        automation_error_number: denial.flatten(),
    })
    .expect("native report")))
}
/// # Safety
/// Run must be null or exclusively owned, with no concurrent calls remaining.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_destroy(run: *mut DesktopActionsActionRun) {
    if !run.is_null() {
        drop(unsafe { Box::from_raw(run) });
    }
}
