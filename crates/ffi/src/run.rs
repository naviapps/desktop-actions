use crate::DesktopActionsJson;
use desktop_actions::{ActionExecution, ActionRequest, ActionResult, Method, PermissionHint, Step};
use serde::{Serialize, Serializer};
use std::sync::Mutex;

/// Owned plan and result reducer. No native effects or callbacks occur under its lock.
pub struct DesktopActionsActionRun(Mutex<Run>);

struct Run {
    execution: ActionExecution,
    focused_window: Option<Method>,
}

pub(super) enum WindowClaimError {
    InvalidStep,
    WrongThread { placement: bool },
}

impl DesktopActionsActionRun {
    pub(super) fn take_focused_window(
        &self,
        id: u64,
        can_dispatch: bool,
    ) -> Result<Method, WindowClaimError> {
        let mut run = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if run.execution.pending_step_id() != Some(id) {
            return Err(WindowClaimError::InvalidStep);
        }
        let method = run
            .focused_window
            .as_ref()
            .ok_or(WindowClaimError::InvalidStep)?;
        if !can_dispatch {
            return Err(WindowClaimError::WrongThread {
                placement: matches!(
                    method,
                    Method::WindowPlacement { .. } | Method::WindowMove { .. }
                ),
            });
        }
        Ok(run
            .focused_window
            .take()
            .expect("checked outstanding window method"))
    }
}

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
    Box::into_raw(Box::new(DesktopActionsActionRun(Mutex::new(Run {
        execution: run,
        focused_window: None,
    }))))
}
/// Claim a step with ordered requiredPermissions and macosSyntheticKeyEventsOnly.
/// The Boolean classifies the complete macOS plan, including fallbacks.
/// # Safety
/// Run must be live. The returned owner contains JSON null at completion or an
/// object with its ID, instruction, and permissions. Claiming a new step before
/// recording the current result fails.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_next(
    run: *const DesktopActionsActionRun,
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
    struct Next<'a> {
        id: u64,
        step: &'a Step,
        required_permissions: Permissions,
        macos_synthetic_key_events_only: bool,
    }
    let mut run = run.0.lock().unwrap_or_else(|e| e.into_inner());
    let Ok(step) = run.execution.next_step() else {
        return DesktopActionsJson::invalid();
    };
    let Some((id, step)) = step else {
        return DesktopActionsJson::result(Ok(b"null".to_vec()));
    };
    let next = Next {
        id,
        step: &step,
        required_permissions: Permissions(
            run.execution
                .pending_permission_hints()
                .expect("native step claimed"),
        ),
        macos_synthetic_key_events_only: run.execution.macos_synthetic_key_events_only(),
    };
    let data = serde_json::to_vec(&next).expect("native step");
    if run.execution.platform() == desktop_actions::Platform::Macos {
        run.focused_window = match step.method {
            Method::WindowPlacement { .. }
            | Method::WindowMove { .. }
            | Method::WindowClose {}
            | Method::WindowMinimize {}
            | Method::WindowToggleFullScreen {} => Some(step.method),
            _ => None,
        };
    }
    DesktopActionsJson::result(Ok(data))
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
    let mut run = run.0.lock().unwrap_or_else(|e| e.into_inner());
    if run.execution.record(id, result, duration).is_err() {
        return 1;
    }
    run.focused_window = None;
    0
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
    let run = run.0.lock().unwrap_or_else(|e| e.into_inner());
    let state = &run.execution;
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
