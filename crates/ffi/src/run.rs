use crate::{DesktopActionsJson, macos::failure};
use desktop_actions::{
    ActionExecution, ActionRequest, ActionResult, ErrorCode, ExecutionError, MacosPrerequisite,
    Method, Permission, Platform, Step,
};
use serde::Serialize;
#[cfg(any(target_os = "macos", test))]
use std::sync::Weak;
use std::sync::{Arc, Mutex};
use std::time::Instant;

/// Owned plan and result reducer. No native effects or callbacks occur under its lock.
pub struct DesktopActionsActionRun(Arc<Mutex<Run>>);

struct Run {
    execution: ActionExecution,
    native_step: Option<NativeStep>,
    mode: RunMode,
}

enum RunMode {
    Fresh,
    Manual,
    Managed(Option<ManagedAttempt>),
}

struct ManagedAttempt {
    started_at: Instant,
    prerequisites: [DesktopActionsMacosPrerequisite; 3],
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

/// Selects the handler for a claimed macOS instruction.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DesktopActionsMacosDispatch {
    Invalid = 0,
    Finished = 1,
    Host = 2,
    Native = 3,
    MainThread = 4,
    Editing = 5,
    Subprocess = 6,
    ApplicationLaunch = 7,
}

/// Native preparation operations in the order supplied by the action run.
#[repr(C)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DesktopActionsMacosPrerequisite {
    None = 0,
    Accessibility = 1,
    SyntheticKeyEvents = 2,
    StartSystemEvents = 3,
    Automation = 4,
    ScreenRecording = 5,
}

impl From<MacosPrerequisite> for DesktopActionsMacosPrerequisite {
    fn from(value: MacosPrerequisite) -> Self {
        match value {
            MacosPrerequisite::Accessibility => Self::Accessibility,
            MacosPrerequisite::SyntheticKeyEvents => Self::SyntheticKeyEvents,
            MacosPrerequisite::StartSystemEvents => Self::StartSystemEvents,
            MacosPrerequisite::Automation => Self::Automation,
            MacosPrerequisite::ScreenRecording => Self::ScreenRecording,
        }
    }
}

/// A claimed step ID, handler, ordered prerequisites padded with None, and optional Step JSON.
/// Release a non-null step with desktop_actions_json_destroy. It is independent of the run.
#[repr(C)]
pub struct DesktopActionsMacosRunStep {
    pub id: u64,
    pub dispatch: DesktopActionsMacosDispatch,
    pub prerequisites: [DesktopActionsMacosPrerequisite; 3],
    pub step: *mut DesktopActionsJson,
}

impl DesktopActionsMacosRunStep {
    fn new(dispatch: DesktopActionsMacosDispatch) -> Self {
        Self {
            id: 0,
            dispatch,
            prerequisites: [DesktopActionsMacosPrerequisite::None; 3],
            step: std::ptr::null_mut(),
        }
    }

    fn claimed(
        execution: &ActionExecution,
        id: u64,
        step: &Step,
        dispatch: DesktopActionsMacosDispatch,
    ) -> Self {
        let mut claimed = Self::new(dispatch);
        claimed.id = id;
        for (index, prerequisite) in execution.macos_prerequisites(step).enumerate() {
            claimed.prerequisites[index] = prerequisite.into();
        }
        claimed
    }
}

/// Begin a managed macOS run with step ID zero.
pub const DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN: u32 = 0u32;
/// Commit an approved host step or the outcome already staged by native dispatch.
pub const DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT: u32 = 1u32;
pub const DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_ACCESSIBILITY: u32 = 2u32;
pub const DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_AUTOMATION: u32 = 3u32;
pub const DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_SCREEN_RECORDING: u32 = 4u32;
pub const DESKTOP_ACTIONS_MACOS_ADVANCE_SYSTEM_EVENTS_UNAVAILABLE: u32 = 5u32;
/// Dispatch could not start and the native instruction is still outstanding.
pub const DESKTOP_ACTIONS_MACOS_ADVANCE_DISPATCH_FAILED: u32 = 6u32;

impl ManagedAttempt {
    fn failure(&self, outcome: u32) -> Option<ActionResult> {
        use DesktopActionsMacosPrerequisite::{
            Accessibility, Automation, ScreenRecording, StartSystemEvents, SyntheticKeyEvents,
        };

        let requires = |prerequisite| self.prerequisites.contains(&prerequisite);
        let permission = match outcome {
            DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_ACCESSIBILITY
                if requires(Accessibility) || requires(SyntheticKeyEvents) =>
            {
                Permission::Accessibility
            }
            DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_AUTOMATION if requires(Automation) => {
                Permission::Automation
            }
            DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_SCREEN_RECORDING if requires(ScreenRecording) => {
                Permission::ScreenRecording
            }
            DESKTOP_ACTIONS_MACOS_ADVANCE_SYSTEM_EVENTS_UNAVAILABLE
                if requires(StartSystemEvents) =>
            {
                return Some(failure(
                    ErrorCode::InternalError,
                    "System Events is not running.",
                    None,
                ));
            }
            DESKTOP_ACTIONS_MACOS_ADVANCE_DISPATCH_FAILED => {
                return Some(failure(
                    ErrorCode::InternalError,
                    "Native action dispatch failed.",
                    None,
                ));
            }
            _ => return None,
        };
        Some(failure(ErrorCode::PermissionDenied, "", Some(permission)))
    }
}

fn host_outcome(method: &Method) -> ActionResult {
    match method {
        Method::InvalidInput { message } => failure(ErrorCode::InvalidInput, message, None),
        Method::WindowsPhysicalKey { .. } | Method::LockSession {} | Method::ToggleDesktop {} => {
            failure(
                ErrorCode::UnsupportedAction,
                "This instruction requires Windows.",
                None,
            )
        }
        _ => failure(
            ErrorCode::InternalError,
            "Unexpected host action instruction.",
            None,
        ),
    }
}

struct MacosRoute {
    dispatch: DesktopActionsMacosDispatch,
    requires_check: bool,
    main_thread_error: Option<&'static str>,
}

impl MacosRoute {
    fn for_method(method: &Method) -> Self {
        use DesktopActionsMacosDispatch::{
            ApplicationLaunch, Editing, Host, MainThread, Native, Subprocess,
        };

        let (dispatch, requires_check, main_thread_error) = match method {
            Method::KeyEvent { .. } | Method::SystemKey { .. } => (Native, true, None),
            Method::MacosEditingKey { .. } => (
                Editing,
                true,
                Some("Native editing shortcut requires the main thread"),
            ),
            Method::OpenUrl { .. } | Method::OpenFolder { .. } | Method::RunShortcut { .. } => (
                MainThread,
                true,
                Some("native workspace operation requires the main thread"),
            ),
            Method::HideFrontmostApplication {} | Method::TerminateFrontmostApplication {} => (
                MainThread,
                true,
                Some("native application control requires the main thread"),
            ),
            Method::WindowPlacement { .. } | Method::WindowMove { .. } => (
                MainThread,
                false,
                Some("native window placement requires the main thread"),
            ),
            Method::WindowClose {}
            | Method::WindowMinimize {}
            | Method::WindowToggleFullScreen {} => (
                MainThread,
                false,
                Some("native window operation requires the main thread"),
            ),
            Method::AppleScript { .. } | Method::ScreenCapture { .. } => (Subprocess, false, None),
            Method::LaunchApplication { .. } => (
                ApplicationLaunch,
                false,
                Some("native application launch requires the main thread"),
            ),
            Method::InvalidInput { .. }
            | Method::WindowsPhysicalKey { .. }
            | Method::KeyboardShortcut { .. }
            | Method::LockSession {}
            | Method::ToggleDesktop {} => (Host, false, None),
        };
        Self {
            dispatch,
            requires_check,
            main_thread_error,
        }
    }

    fn validate_thread(&self, on_main_thread: Option<bool>) -> Result<(), NativeClaimError> {
        match (on_main_thread, self.main_thread_error) {
            (None, _) => Err(NativeClaimError::Unavailable(
                "This instruction requires macOS.",
            )),
            (Some(false), Some(message)) => Err(NativeClaimError::Unavailable(message)),
            (Some(_), _) => Ok(()),
        }
    }
}

impl Run {
    fn claim_manual<T>(
        &mut self,
        prepare: impl FnOnce(&ActionExecution, u64, &Step, DesktopActionsMacosDispatch) -> T,
    ) -> Result<Option<T>, ExecutionError> {
        if matches!(self.mode, RunMode::Managed(_)) {
            return Err(ExecutionError::StepOutstanding);
        }
        self.mode = RunMode::Manual;
        self.claim_next(prepare)
    }

    fn advance(&mut self, id: u64, outcome: u32) -> DesktopActionsMacosRunStep {
        use DesktopActionsMacosDispatch::{Finished, Host, Invalid};

        let invalid = || DesktopActionsMacosRunStep::new(Invalid);
        if self.execution.platform() != Platform::Macos {
            return invalid();
        }
        match (&self.mode, outcome) {
            (RunMode::Fresh, DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN) if id == 0 => {}
            (RunMode::Managed(Some(attempt)), outcome) => {
                let duration = Some(attempt.started_at.elapsed().as_secs_f64());
                let result = if outcome == DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT {
                    None
                } else {
                    let Some(failure) = attempt.failure(outcome) else {
                        return invalid();
                    };
                    Some(failure)
                };
                if !self.record(id, result, duration) {
                    return invalid();
                }
            }
            _ => return invalid(),
        }

        let mut staged_host = None;
        match self.claim_next(|execution, id, step, dispatch| {
            if dispatch == Host {
                staged_host = Some(host_outcome(&step.method));
            }
            DesktopActionsMacosRunStep::claimed(execution, id, step, dispatch)
        }) {
            Ok(Some(step)) => {
                if let Some(result) = staged_host {
                    self.native_step = Some(NativeStep::Finished(result));
                }
                self.mode = RunMode::Managed(Some(ManagedAttempt {
                    started_at: Instant::now(),
                    prerequisites: step.prerequisites,
                }));
                step
            }
            Ok(None) => {
                self.mode = RunMode::Managed(None);
                DesktopActionsMacosRunStep::new(Finished)
            }
            Err(_) => invalid(),
        }
    }

    fn record(&mut self, id: u64, result: Option<ActionResult>, duration: Option<f64>) -> bool {
        let recorded = match (self.native_step.as_ref(), result) {
            (Some(NativeStep::Finished(_)), None) => {
                self.execution.record_with(id, duration, || {
                    let Some(NativeStep::Finished(result)) = self.native_step.take() else {
                        unreachable!("checked native outcome");
                    };
                    result
                })
            }
            (Some(NativeStep::Running | NativeStep::Finished(_)), _) | (_, None) => return false,
            (_, Some(result)) => self.execution.record(id, result, duration),
        };
        if recorded.is_err() {
            return false;
        }
        self.native_step = None;
        true
    }

    fn claim_next<T>(
        &mut self,
        prepare: impl FnOnce(&ActionExecution, u64, &Step, DesktopActionsMacosDispatch) -> T,
    ) -> Result<Option<T>, ExecutionError> {
        let Some((id, step)) = self.execution.next_step()? else {
            return Ok(None);
        };
        let dispatch = if self.execution.platform() == Platform::Macos {
            MacosRoute::for_method(&step.method).dispatch
        } else {
            DesktopActionsMacosDispatch::Host
        };
        let result = prepare(&self.execution, id, &step, dispatch);
        self.native_step = (dispatch != DesktopActionsMacosDispatch::Host)
            .then_some(NativeStep::Ready(step.method));
        Ok(Some(result))
    }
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
            use DesktopActionsMacosDispatch::{Editing, MainThread, Native};

            let route = MacosRoute::for_method(method);
            if !matches!(route.dispatch, Native | MainThread | Editing)
                || (route.requires_check && !has_check)
            {
                return Err(NativeClaimError::InvalidStep);
            }
            route.validate_thread(on_main_thread)
        })
    }

    pub(super) fn take_subprocess_step(&self, id: u64) -> Result<Method, NativeClaimError> {
        self.claim_native_step(id, |method| {
            if MacosRoute::for_method(method).dispatch != DesktopActionsMacosDispatch::Subprocess {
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
            let route = MacosRoute::for_method(method);
            if route.dispatch != DesktopActionsMacosDispatch::ApplicationLaunch {
                return Err(NativeClaimError::InvalidStep);
            }
            route.validate_thread(on_main_thread)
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
            mode: RunMode::Fresh,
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
    match run.claim_manual(|execution, id, step, _| {
        serde_json::to_vec(&Next {
            id,
            step,
            prerequisites: execution.macos_prerequisites(step).collect(),
        })
        .expect("native step")
    }) {
        Ok(Some(data)) => DesktopActionsJson::result(Ok(data)),
        Ok(None) => DesktopActionsJson::result(Ok(b"null".to_vec())),
        Err(_) => DesktopActionsJson::invalid(),
    }
}

/// Claim a macOS step. Set include_step to 1 to receive standalone Step JSON
/// for every claimed step, or 0 to receive JSON only for Host steps. Finished
/// and Invalid have zero ID, no prerequisites and null step. Invalid leaves
/// the run unchanged.
///
/// # Safety
/// Run must be null or live. Release any non-null returned step exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_run_next(
    run: *const DesktopActionsActionRun,
    include_step: u32,
) -> DesktopActionsMacosRunStep {
    use DesktopActionsMacosDispatch::{Finished, Host, Invalid};

    let Some(run) = (unsafe { run.as_ref() }) else {
        return DesktopActionsMacosRunStep::new(Invalid);
    };
    if include_step > 1 {
        return DesktopActionsMacosRunStep::new(Invalid);
    }
    let mut run = run.0.lock().unwrap_or_else(|e| e.into_inner());
    if run.execution.platform() != Platform::Macos {
        return DesktopActionsMacosRunStep::new(Invalid);
    }
    match run.claim_manual(|execution, id, step, dispatch| {
        let mut claimed = DesktopActionsMacosRunStep::claimed(execution, id, step, dispatch);
        if include_step == 1 || dispatch == Host {
            claimed.step = DesktopActionsJson::result(Ok(serde_json::to_vec(step).expect("step")));
        }
        claimed
    }) {
        Ok(Some(step)) => step,
        Ok(None) => DesktopActionsMacosRunStep::new(Finished),
        Err(_) => DesktopActionsMacosRunStep::new(Invalid),
    }
}

/// Begins a managed macOS run or records its current attempt and claims the next step.
/// Rust classifies host instructions and preparation failures, measures attempt duration,
/// and applies fallback policy. Host steps require approval and a COMMIT just like an
/// approved native step with a staged result. Every returned step has a null JSON pointer.
/// Invalid input returns Invalid without consuming the outstanding attempt. A run
/// uses either this protocol or the manual claim and record functions.
///
/// # Safety
/// Run must be null or live. Before advancing, finish any native operation for the
/// outstanding step. A cancelled host may abandon the run instead of recording.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_run_advance(
    run: *const DesktopActionsActionRun,
    previous_id: u64,
    outcome: u32,
) -> DesktopActionsMacosRunStep {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return DesktopActionsMacosRunStep::new(DesktopActionsMacosDispatch::Invalid);
    };
    run.0
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .advance(previous_id, outcome)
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
    if matches!(guard.mode, RunMode::Managed(_)) {
        return 1;
    }
    u32::from(!guard.record(id, result, duration))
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

#[cfg(test)]
mod tests {
    use super::*;

    fn run(step: &str) -> Box<DesktopActionsActionRun> {
        let input = format!(r#"[{{"method":{step}}}]"#);
        run_from_input(&input, 1)
    }

    fn run_from_input(input: &str, kind: u32) -> Box<DesktopActionsActionRun> {
        let run = unsafe { desktop_actions_run_create(input.as_ptr(), input.len(), 0, kind) };
        assert!(!run.is_null());
        unsafe { Box::from_raw(run) }
    }

    #[test]
    fn typed_claim_routes_normalized_methods_and_prepares_prerequisites() {
        use DesktopActionsMacosDispatch::{
            ApplicationLaunch, Editing, Host, MainThread, Native, Subprocess,
        };
        use DesktopActionsMacosPrerequisite::{
            Accessibility, Automation, None, ScreenRecording, StartSystemEvents, SyntheticKeyEvents,
        };

        for (method, dispatch, prerequisites) in [
            (
                r#"{"kind":"keyboard-shortcut","value":"cmd+c"}"#,
                Native,
                [SyntheticKeyEvents, None, None],
            ),
            (
                r#"{"kind":"macos-editing-key","letter":122,"shift":true}"#,
                Editing,
                [SyntheticKeyEvents, None, None],
            ),
            (
                r#"{"kind":"apple-script","source":"return 1","launchesSystemEvents":false,"usesAccessibility":false}"#,
                Subprocess,
                [Automation, None, None],
            ),
            (
                r#"{"kind":"apple-script","source":"return 1","launchesSystemEvents":true,"usesAccessibility":true}"#,
                Subprocess,
                [Accessibility, StartSystemEvents, Automation],
            ),
            (
                r#"{"kind":"screen-capture","arguments":[]}"#,
                Subprocess,
                [ScreenRecording, None, None],
            ),
            (
                r#"{"kind":"launch-application","value":"Example"}"#,
                ApplicationLaunch,
                [None; 3],
            ),
            (
                r#"{"kind":"window-close"}"#,
                MainThread,
                [Accessibility, None, None],
            ),
            (
                r#"{"kind":"window-move","request":{"direction":"next"}}"#,
                MainThread,
                [Accessibility, None, None],
            ),
            (
                r#"{"kind":"invalid-input","message":"Invalid input"}"#,
                Host,
                [None; 3],
            ),
        ]
        .into_iter()
        .chain(
            [
                r#"{"kind":"open-url","value":"https://example.com"}"#,
                r#"{"kind":"open-folder","value":"/Applications"}"#,
                r#"{"kind":"run-shortcut","value":"Example"}"#,
                r#"{"kind":"hide-frontmost-application"}"#,
                r#"{"kind":"terminate-frontmost-application"}"#,
            ]
            .map(|method| (method, MainThread, [None; 3])),
        ) {
            let run = run(method);
            let claimed = unsafe { desktop_actions_macos_run_next(&*run, 0) };
            assert_eq!(claimed.id, 1, "{method}");
            assert_eq!(claimed.dispatch, dispatch, "{method}");
            assert_eq!(claimed.prerequisites, prerequisites, "{method}");
            assert_eq!(claimed.step.is_null(), dispatch != Host, "{method}");
            unsafe { crate::desktop_actions_json_destroy(claimed.step) };
        }
    }

    #[test]
    fn typed_claim_preserves_exact_placement_coordinates() {
        let request =
            r#"{"placement":{"kind":"fill"},"screen":{"kind":"point","x":-0.0,"y":5e-324}}"#;
        let action = format!(r#"{{"kind":"action.window.placement","input":{request}}}"#);
        let step = format!(r#"{{"kind":"window-placement","request":{request}}}"#);
        for run in [run_from_input(&action, 0), run(&step)] {
            let claimed = unsafe { desktop_actions_macos_run_next(&*run, 1) };
            assert_eq!(claimed.dispatch, DesktopActionsMacosDispatch::MainThread);
            assert!(!claimed.step.is_null());
            let step = unsafe { Box::from_raw(claimed.step) };
            let step: serde_json::Value = serde_json::from_slice(&step.data).unwrap();
            let screen = &step["method"]["request"]["screen"];
            assert_eq!(
                screen["x"].as_f64().unwrap().to_bits(),
                (-0.0_f64).to_bits()
            );
            assert_eq!(screen["y"].as_f64().unwrap().to_bits(), 1);
        }
    }

    #[test]
    fn typed_claim_keeps_the_normalized_native_operand_until_dispatch() {
        let run = run(r#"{"kind":"open-folder","value":"  /fixture  "}"#);
        let claimed = unsafe { desktop_actions_macos_run_next(&*run, 0) };
        assert_eq!(claimed.dispatch, DesktopActionsMacosDispatch::MainThread);
        assert!(claimed.step.is_null());
        assert!(matches!(
            run.take_native_step(claimed.id, Some(false), true),
            Err(NativeClaimError::Unavailable(
                "native workspace operation requires the main thread"
            ))
        ));
        assert!(matches!(
            run.take_native_step(claimed.id, Some(true), true),
            Ok(Method::OpenFolder { value }) if value == "/fixture"
        ));
        run.finish_native_step(claimed.id, ActionResult::success());
        assert_eq!(
            unsafe { desktop_actions_run_record(&*run, claimed.id, std::ptr::null(), 0, 0.0, 0) },
            0
        );
        let terminal = unsafe { desktop_actions_macos_run_next(&*run, 0) };
        assert_eq!(terminal.dispatch, DesktopActionsMacosDispatch::Finished);
    }
}
