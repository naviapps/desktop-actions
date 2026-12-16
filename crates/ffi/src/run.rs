use crate::DesktopActionsJson;
use desktop_actions::{
    ActionExecution, ActionRequest, ActionResult, MacosPrerequisite, Method, Step,
};
use serde::Serialize;
#[cfg(any(target_os = "macos", test))]
use std::sync::Weak;
use std::sync::{Arc, Mutex};

/// Owned plan and result reducer. No native effects or callbacks occur under its lock.
pub struct DesktopActionsActionRun(Arc<Mutex<Run>>);

struct Run {
    execution: ActionExecution,
    native_step: Option<NativeStep>,
}

enum NativeStep {
    Ready(Method),
    Running,
    Finished(ActionResult),
}

pub(super) enum NativeClaimError {
    InvalidStep,
    Unavailable(&'static str),
}

fn is_subprocess_step(method: &Method) -> bool {
    matches!(
        method,
        Method::AppleScript { .. } | Method::ScreenCapture { .. }
    )
}

fn is_workspace_step(method: &Method) -> bool {
    matches!(
        method,
        Method::OpenUrl { .. } | Method::OpenFolder { .. } | Method::RunShortcut { .. }
    )
}

fn is_frontmost_step(method: &Method) -> bool {
    matches!(
        method,
        Method::HideFrontmostApplication {} | Method::TerminateFrontmostApplication {}
    )
}

#[cfg(any(target_os = "macos", test))]
pub(super) struct NativeStepCompletion {
    run: Weak<Mutex<Run>>,
    id: u64,
}

#[cfg(any(target_os = "macos", test))]
impl NativeStepCompletion {
    pub(super) fn finish(&self, result: ActionResult) -> bool {
        self.run
            .upgrade()
            .is_some_and(|run| finish_native_step(&run, self.id, result))
    }
}

impl DesktopActionsActionRun {
    pub(super) fn take_native_step(
        &self,
        id: u64,
        on_main_thread: Option<bool>,
        has_check: bool,
    ) -> Result<Method, NativeClaimError> {
        self.claim_native_step(id, |method| {
            let requires_check = is_workspace_step(method)
                || is_frontmost_step(method)
                || matches!(
                    method,
                    Method::KeyEvent { .. }
                        | Method::MacosEditingKey { .. }
                        | Method::SystemKey { .. }
                );
            if is_subprocess_step(method)
                || matches!(method, Method::LaunchApplication { .. })
                || (requires_check && !has_check)
            {
                return Err(NativeClaimError::InvalidStep);
            }
            let Some(on_main_thread) = on_main_thread else {
                return Err(NativeClaimError::Unavailable(
                    "This instruction requires macOS.",
                ));
            };
            if !on_main_thread {
                let message = match method {
                    Method::KeyEvent { .. } | Method::SystemKey { .. } => None,
                    Method::MacosEditingKey { .. } => {
                        Some("Native editing shortcut requires the main thread")
                    }
                    Method::WindowPlacement { .. } | Method::WindowMove { .. } => {
                        Some("native window placement requires the main thread")
                    }
                    method if is_workspace_step(method) => {
                        Some("native workspace operation requires the main thread")
                    }
                    method if is_frontmost_step(method) => {
                        Some("native application control requires the main thread")
                    }
                    _ => Some("native window operation requires the main thread"),
                };
                if let Some(message) = message {
                    return Err(NativeClaimError::Unavailable(message));
                }
            }
            Ok(())
        })
    }

    pub(super) fn take_subprocess_step(&self, id: u64) -> Result<Method, NativeClaimError> {
        self.claim_native_step(id, |method| {
            if !is_subprocess_step(method) {
                return Err(NativeClaimError::InvalidStep);
            }
            if !cfg!(target_os = "macos") {
                return Err(NativeClaimError::Unavailable(
                    "This instruction requires macOS.",
                ));
            }
            Ok(())
        })
    }

    pub(super) fn take_application_launch(
        &self,
        id: u64,
        on_main_thread: Option<bool>,
    ) -> Result<Method, NativeClaimError> {
        self.claim_native_step(id, |method| {
            if !matches!(method, Method::LaunchApplication { .. }) {
                return Err(NativeClaimError::InvalidStep);
            }
            match on_main_thread {
                Some(true) => Ok(()),
                Some(false) => Err(NativeClaimError::Unavailable(
                    "native application launch requires the main thread",
                )),
                None => Err(NativeClaimError::Unavailable(
                    "This instruction requires macOS.",
                )),
            }
        })
    }

    #[cfg(target_os = "macos")]
    pub(super) fn restore_application_launch(&self, id: u64, value: String) {
        let mut run = self.0.lock().unwrap_or_else(|e| e.into_inner());
        assert_eq!(run.execution.pending_step_id(), Some(id));
        assert!(matches!(run.native_step, Some(NativeStep::Running)));
        run.native_step = Some(NativeStep::Ready(Method::LaunchApplication { value }));
    }

    #[cfg(any(target_os = "macos", test))]
    pub(super) fn native_completion(&self, id: u64) -> NativeStepCompletion {
        NativeStepCompletion {
            run: Arc::downgrade(&self.0),
            id,
        }
    }

    fn claim_native_step(
        &self,
        id: u64,
        validate: impl FnOnce(&Method) -> Result<(), NativeClaimError>,
    ) -> Result<Method, NativeClaimError> {
        let mut run = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if run.execution.pending_step_id() != Some(id) {
            return Err(NativeClaimError::InvalidStep);
        }
        let Some(NativeStep::Ready(method)) = run.native_step.as_ref() else {
            return Err(NativeClaimError::InvalidStep);
        };
        validate(method)?;
        let Some(NativeStep::Ready(method)) = run.native_step.replace(NativeStep::Running) else {
            unreachable!("checked outstanding native method");
        };
        Ok(method)
    }

    pub(super) fn finish_native_step(&self, id: u64, result: ActionResult) {
        assert!(finish_native_step(&self.0, id, result));
    }
}

fn finish_native_step(run: &Mutex<Run>, id: u64, result: ActionResult) -> bool {
    let mut run = run.lock().unwrap_or_else(|e| e.into_inner());
    if run.execution.pending_step_id() != Some(id)
        || !matches!(run.native_step, Some(NativeStep::Running))
    {
        return false;
    }
    run.native_step = Some(NativeStep::Finished(result));
    true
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
    Box::into_raw(Box::new(DesktopActionsActionRun(Arc::new(Mutex::new(
        Run {
            execution: run,
            native_step: None,
        },
    )))))
}
/// Claim a step with the ordered native prerequisites to complete before dispatch.
/// # Safety
/// Run must be live. The returned owner contains JSON null at completion or an
/// object with its ID, instruction, and prerequisites. Claiming a new step before
/// recording the current result fails.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_run_next(
    run: *const DesktopActionsActionRun,
) -> *mut DesktopActionsJson {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return DesktopActionsJson::invalid();
    };
    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Next<'a> {
        id: u64,
        step: &'a Step,
        prerequisites: Vec<MacosPrerequisite>,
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
        prerequisites: run.execution.macos_prerequisites(&step).collect(),
    };
    let data = serde_json::to_vec(&next).expect("native step");
    if run.execution.platform() == desktop_actions::Platform::Macos {
        let native = is_subprocess_step(&step.method)
            || is_workspace_step(&step.method)
            || is_frontmost_step(&step.method)
            || matches!(
                step.method,
                Method::LaunchApplication { .. }
                    | Method::KeyEvent { .. }
                    | Method::MacosEditingKey { .. }
                    | Method::SystemKey { .. }
                    | Method::WindowPlacement { .. }
                    | Method::WindowMove { .. }
                    | Method::WindowClose {}
                    | Method::WindowMinimize {}
                    | Method::WindowToggleFullScreen {}
            );
        run.native_step = native.then_some(NativeStep::Ready(step.method));
    }
    DesktopActionsJson::result(Ok(data))
}
/// # Safety
/// Run and any supplied result bytes must be live. Supply null data and zero
/// length to record a finished native outcome. Otherwise supply a
/// host-produced ActionResult as JSON. Zero means accepted; one means invalid
/// input or sequence. Failed records leave the outstanding step unchanged.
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
    let result = if data.is_null() && length == 0 {
        None
    } else {
        let Some(bytes) = (unsafe { crate::input_bytes(data, length) }) else {
            return 1;
        };
        let Ok(result) = serde_json::from_slice::<ActionResult>(bytes) else {
            return 1;
        };
        Some(result)
    };
    let duration = (has_duration == 1).then_some(duration_seconds);
    let mut guard = run.0.lock().unwrap_or_else(|e| e.into_inner());
    let Run {
        execution,
        native_step,
    } = &mut *guard;
    let recorded = match (native_step.as_ref(), result) {
        (Some(NativeStep::Finished(_)), None) => execution.record_with(id, duration, || {
            let Some(NativeStep::Finished(result)) = native_step.take() else {
                unreachable!("checked native outcome");
            };
            result
        }),
        (Some(NativeStep::Running | NativeStep::Finished(_)), _) | (_, None) => return 1,
        (_, Some(result)) => execution.record(id, result, duration),
    };
    if recorded.is_err() {
        return 1;
    }
    *native_step = None;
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
