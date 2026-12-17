use crate::failure;
use desktop_actions::{
    ActionExecution, ActionExecutionReport, ActionRequest, ActionResult, ErrorCode, ExecutionError,
    MacosPrerequisite, Method, Permission, Platform, Step,
};
use serde::Serialize;
#[cfg(any(target_os = "macos", test))]
use std::sync::Weak;
use std::sync::{Arc, Mutex};
use std::time::Instant;

/// Owns ordered effects and their results for one run. No effects or callbacks run under its lock.
pub struct ActionRun(Arc<Mutex<Run>>);

/// Selects the host or native handler for a claimed instruction.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Dispatch {
    Host,
    Native,
    MainThread,
    Editing,
    Subprocess,
    ApplicationLaunch,
}

/// Rejects a native operation without consuming its outstanding instruction.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DispatchError {
    InvalidStep,
    Unavailable(&'static str),
    Cancelled,
}

/// How the host resolved the current managed step.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AdvanceOutcome {
    Begin,
    Commit,
    Denied(Permission),
    SystemEventsUnavailable,
    DispatchFailed,
}

/// The handler and ordered prerequisites for an outstanding step.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StepInfo {
    pub id: u64,
    pub dispatch: Dispatch,
    pub prerequisites: [Option<MacosPrerequisite>; 3],
}

impl StepInfo {
    fn new(execution: &ActionExecution, id: u64, step: &Step, dispatch: Dispatch) -> Self {
        let mut prerequisites = [None; 3];
        for (index, prerequisite) in execution.macos_prerequisites(step).enumerate() {
            prerequisites[index] = Some(prerequisite);
        }
        Self {
            id,
            dispatch,
            prerequisites,
        }
    }
}

/// A manually claimed step with its optional instruction.
#[derive(Debug)]
pub struct ClaimedStep {
    pub info: StepInfo,
    pub step: Option<Step>,
}

/// The completed report and Automation notification metadata.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RunReport {
    pub outcome: ActionExecutionReport,
    pub notify_automation_denied: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub automation_error_number: Option<i64>,
}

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
    prerequisites: [Option<MacosPrerequisite>; 3],
}

enum NativeStep {
    Ready(Method),
    Running,
    Finished(ActionResult),
}

impl ManagedAttempt {
    fn failure(&self, outcome: AdvanceOutcome) -> Option<ActionResult> {
        use MacosPrerequisite::{
            Accessibility, Automation, ScreenRecording, StartSystemEvents, SyntheticKeyEvents,
        };

        let requires = |prerequisite| self.prerequisites.contains(&Some(prerequisite));
        let permission = match outcome {
            AdvanceOutcome::Denied(Permission::Accessibility)
                if requires(Accessibility) || requires(SyntheticKeyEvents) =>
            {
                Permission::Accessibility
            }
            AdvanceOutcome::Denied(Permission::Automation) if requires(Automation) => {
                Permission::Automation
            }
            AdvanceOutcome::Denied(Permission::ScreenRecording) if requires(ScreenRecording) => {
                Permission::ScreenRecording
            }
            AdvanceOutcome::SystemEventsUnavailable if requires(StartSystemEvents) => {
                return Some(failure(
                    ErrorCode::InternalError,
                    "System Events is not running.",
                    None,
                ));
            }
            AdvanceOutcome::DispatchFailed => {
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
    dispatch: Dispatch,
    requires_check: bool,
    main_thread_error: Option<&'static str>,
}

impl MacosRoute {
    fn for_method(method: &Method) -> Self {
        use Dispatch::{ApplicationLaunch, Editing, Host, MainThread, Native, Subprocess};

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

    fn validate_thread(&self, on_main_thread: Option<bool>) -> Result<(), DispatchError> {
        match (on_main_thread, self.main_thread_error) {
            (None, _) => Err(DispatchError::Unavailable(
                "This instruction requires macOS.",
            )),
            (Some(false), Some(message)) => Err(DispatchError::Unavailable(message)),
            (Some(_), _) => Ok(()),
        }
    }
}

impl Run {
    fn claim_manual<T>(
        &mut self,
        prepare: impl FnOnce(&ActionExecution, u64, &Step, Dispatch) -> T,
    ) -> Result<Option<T>, ExecutionError> {
        if matches!(self.mode, RunMode::Managed(_)) {
            return Err(ExecutionError::StepOutstanding);
        }
        self.mode = RunMode::Manual;
        self.claim_next(prepare)
    }

    fn advance(
        &mut self,
        id: u64,
        outcome: AdvanceOutcome,
    ) -> Result<Option<StepInfo>, ExecutionError> {
        if self.execution.platform() != Platform::Macos {
            return Err(ExecutionError::InvalidStep);
        }
        match (&self.mode, outcome) {
            (RunMode::Fresh, AdvanceOutcome::Begin) if id == 0 => {}
            (RunMode::Managed(Some(attempt)), outcome) => {
                let duration = Some(attempt.started_at.elapsed().as_secs_f64());
                let result = if outcome == AdvanceOutcome::Commit {
                    None
                } else {
                    Some(
                        attempt
                            .failure(outcome)
                            .ok_or(ExecutionError::InvalidStep)?,
                    )
                };
                if !self.record(id, result, duration) {
                    return Err(ExecutionError::InvalidStep);
                }
            }
            _ => return Err(ExecutionError::InvalidStep),
        }

        let mut staged_host = None;
        let step = self.claim_next(|execution, id, step, dispatch| {
            if dispatch == Dispatch::Host {
                staged_host = Some(host_outcome(&step.method));
            }
            StepInfo::new(execution, id, step, dispatch)
        })?;
        if let Some(result) = staged_host {
            self.native_step = Some(NativeStep::Finished(result));
        }
        self.mode = RunMode::Managed(step.map(|step| ManagedAttempt {
            started_at: Instant::now(),
            prerequisites: step.prerequisites,
        }));
        Ok(step)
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
        prepare: impl FnOnce(&ActionExecution, u64, &Step, Dispatch) -> T,
    ) -> Result<Option<T>, ExecutionError> {
        let Some((id, step)) = self.execution.next_step()? else {
            return Ok(None);
        };
        let dispatch = if self.execution.platform() == Platform::Macos {
            MacosRoute::for_method(&step.method).dispatch
        } else {
            Dispatch::Host
        };
        let result = prepare(&self.execution, id, &step, dispatch);
        self.native_step = (dispatch != Dispatch::Host).then_some(NativeStep::Ready(step.method));
        Ok(Some(result))
    }
}

#[cfg(any(target_os = "macos", test))]
pub(crate) struct NativeStepCompletion {
    run: Weak<Mutex<Run>>,
    id: u64,
}

#[cfg(any(target_os = "macos", test))]
impl NativeStepCompletion {
    pub(crate) fn finish(&self, result: ActionResult) -> bool {
        self.run
            .upgrade()
            .is_some_and(|run| finish_native_step(&run, self.id, result))
    }
}

impl ActionRun {
    /// Plans an already validated action.
    pub fn for_action(action: &ActionRequest, platform: Platform) -> Self {
        Self::new(ActionExecution::for_action(action, platform))
    }

    /// Plans a raw action. Invalid input becomes a reportable host instruction with no effect.
    pub fn from_draft(bytes: &[u8], platform: Platform) -> Self {
        match ActionRequest::decode(bytes) {
            Ok(action) => Self::for_action(&action, platform),
            Err(error) => Self::from_steps(
                vec![Step {
                    method: Method::InvalidInput {
                        message: error.message,
                    },
                    is_fallback: false,
                }],
                platform,
            ),
        }
    }

    /// Normalizes caller-supplied instructions before running them.
    pub fn from_steps(steps: Vec<Step>, platform: Platform) -> Self {
        Self::new(ActionExecution::from_steps(steps, platform))
    }

    fn new(execution: ActionExecution) -> Self {
        Self(Arc::new(Mutex::new(Run {
            execution,
            native_step: None,
            mode: RunMode::Fresh,
        })))
    }

    /// Target adapter selected when constructing this run.
    pub fn platform(&self) -> Platform {
        self.0
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .execution
            .platform()
    }

    /// Claims the next manual step. Host instructions always include their method.
    pub fn claim_manual(
        &self,
        include_native_step: bool,
    ) -> Result<Option<ClaimedStep>, ExecutionError> {
        self.0
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .claim_manual(|execution, id, step, dispatch| ClaimedStep {
                info: StepInfo::new(execution, id, step, dispatch),
                step: (include_native_step || dispatch == Dispatch::Host).then(|| step.clone()),
            })
    }

    /// Records a supplied result or commits the staged native result if none is supplied.
    /// Invalid records leave the outstanding step available for retry.
    pub fn record_manual(
        &self,
        id: u64,
        result: Option<ActionResult>,
        duration: Option<f64>,
    ) -> bool {
        let mut run = self.0.lock().unwrap_or_else(|error| error.into_inner());
        !matches!(run.mode, RunMode::Managed(_)) && run.record(id, result, duration)
    }

    /// Starts a managed macOS run with ID zero and Begin, or resolves and advances a pending step.
    /// Ok(None) marks completion. Failed advances leave the outstanding instruction available.
    pub fn advance(
        &self,
        id: u64,
        outcome: AdvanceOutcome,
    ) -> Result<Option<StepInfo>, ExecutionError> {
        self.0
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .advance(id, outcome)
    }

    /// Returns the completed report without invoking any host callback.
    pub fn report(&self) -> Result<RunReport, ExecutionError> {
        let run = self.0.lock().unwrap_or_else(|error| error.into_inner());
        let outcome = run.execution.report_ref()?;
        let denial = run.execution.automation_denial()?;
        Ok(RunReport {
            outcome: outcome.clone(),
            notify_automation_denied: denial.is_some(),
            automation_error_number: denial.flatten(),
        })
    }

    pub(crate) fn take_native_step(
        &self,
        id: u64,
        on_main_thread: Option<bool>,
        has_check: bool,
    ) -> Result<Method, DispatchError> {
        self.claim_native_step(id, |method| {
            use Dispatch::{Editing, MainThread, Native};

            let route = MacosRoute::for_method(method);
            if !matches!(route.dispatch, Native | MainThread | Editing)
                || (route.requires_check && !has_check)
            {
                return Err(DispatchError::InvalidStep);
            }
            route.validate_thread(on_main_thread)
        })
    }

    pub(crate) fn take_subprocess_step(&self, id: u64) -> Result<Method, DispatchError> {
        self.claim_native_step(id, |method| {
            if MacosRoute::for_method(method).dispatch != Dispatch::Subprocess {
                return Err(DispatchError::InvalidStep);
            }
            if !cfg!(target_os = "macos") {
                return Err(DispatchError::Unavailable(
                    "This instruction requires macOS.",
                ));
            }
            Ok(())
        })
    }

    pub(crate) fn take_application_launch(
        &self,
        id: u64,
        on_main_thread: Option<bool>,
    ) -> Result<Method, DispatchError> {
        self.claim_native_step(id, |method| {
            let route = MacosRoute::for_method(method);
            if route.dispatch != Dispatch::ApplicationLaunch {
                return Err(DispatchError::InvalidStep);
            }
            route.validate_thread(on_main_thread)
        })
    }

    #[cfg(target_os = "macos")]
    pub(crate) fn restore_application_launch(&self, id: u64, value: String) {
        let mut run = self.0.lock().unwrap_or_else(|e| e.into_inner());
        assert_eq!(run.execution.pending_step_id(), Some(id));
        assert!(matches!(run.native_step, Some(NativeStep::Running)));
        run.native_step = Some(NativeStep::Ready(Method::LaunchApplication { value }));
    }

    #[cfg(any(target_os = "macos", test))]
    pub(crate) fn native_completion(&self, id: u64) -> NativeStepCompletion {
        NativeStepCompletion {
            run: Arc::downgrade(&self.0),
            id,
        }
    }

    fn claim_native_step(
        &self,
        id: u64,
        validate: impl FnOnce(&Method) -> Result<(), DispatchError>,
    ) -> Result<Method, DispatchError> {
        let mut run = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if run.execution.pending_step_id() != Some(id) {
            return Err(DispatchError::InvalidStep);
        }
        let Some(NativeStep::Ready(method)) = run.native_step.as_ref() else {
            return Err(DispatchError::InvalidStep);
        };
        validate(method)?;
        let Some(NativeStep::Ready(method)) = run.native_step.replace(NativeStep::Running) else {
            unreachable!("checked outstanding native method");
        };
        Ok(method)
    }

    pub(crate) fn finish_native_step(&self, id: u64, result: ActionResult) {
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
