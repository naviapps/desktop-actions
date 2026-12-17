use crate::DesktopActionsJson;
use desktop_actions::{ActionResult, MacosPrerequisite, Permission, Platform, Step};
use desktop_actions_macos::{ActionRun, AdvanceOutcome, ClaimedStep, Dispatch, StepInfo};
use serde::Serialize;

/// Owned plan and result reducer. No native effects or callbacks occur under its lock.
pub struct DesktopActionsActionRun(pub(super) ActionRun);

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

    fn claimed(info: StepInfo) -> Self {
        let dispatch = match info.dispatch {
            Dispatch::Host => DesktopActionsMacosDispatch::Host,
            Dispatch::Native => DesktopActionsMacosDispatch::Native,
            Dispatch::MainThread => DesktopActionsMacosDispatch::MainThread,
            Dispatch::Editing => DesktopActionsMacosDispatch::Editing,
            Dispatch::Subprocess => DesktopActionsMacosDispatch::Subprocess,
            Dispatch::ApplicationLaunch => DesktopActionsMacosDispatch::ApplicationLaunch,
        };
        Self {
            id: info.id,
            dispatch,
            prerequisites: info
                .prerequisites
                .map(|value| value.map_or(DesktopActionsMacosPrerequisite::None, Into::into)),
            step: std::ptr::null_mut(),
        }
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
        0 => ActionRun::from_draft(bytes, platform),
        1 => match serde_json::from_slice::<Vec<Step>>(bytes) {
            Ok(steps) => ActionRun::from_steps(steps, platform),
            Err(_) => return std::ptr::null_mut(),
        },
        _ => return std::ptr::null_mut(),
    };
    Box::into_raw(Box::new(DesktopActionsActionRun(run)))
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
    struct Next {
        id: u64,
        step: Step,
        prerequisites: Vec<MacosPrerequisite>,
    }
    match run.0.claim_manual(true) {
        Ok(Some(ClaimedStep { info, step })) => {
            DesktopActionsJson::result(Ok(serde_json::to_vec(&Next {
                id: info.id,
                step: step.expect("requested full step"),
                prerequisites: info.prerequisites.into_iter().flatten().collect(),
            })
            .expect("native step")))
        }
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
    use DesktopActionsMacosDispatch::{Finished, Invalid};

    let Some(run) = (unsafe { run.as_ref() }) else {
        return DesktopActionsMacosRunStep::new(Invalid);
    };
    if include_step > 1 || run.0.platform() != Platform::Macos {
        return DesktopActionsMacosRunStep::new(Invalid);
    }
    match run.0.claim_manual(include_step == 1) {
        Ok(Some(ClaimedStep { info, step })) => {
            let mut claimed = DesktopActionsMacosRunStep::claimed(info);
            if let Some(step) = step {
                claimed.step =
                    DesktopActionsJson::result(Ok(serde_json::to_vec(&step).expect("step")));
            }
            claimed
        }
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
    use DesktopActionsMacosDispatch::{Finished, Invalid};

    let Some(run) = (unsafe { run.as_ref() }) else {
        return DesktopActionsMacosRunStep::new(Invalid);
    };
    let outcome = match outcome {
        DESKTOP_ACTIONS_MACOS_ADVANCE_BEGIN => AdvanceOutcome::Begin,
        DESKTOP_ACTIONS_MACOS_ADVANCE_COMMIT => AdvanceOutcome::Commit,
        DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_ACCESSIBILITY => {
            AdvanceOutcome::Denied(Permission::Accessibility)
        }
        DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_AUTOMATION => {
            AdvanceOutcome::Denied(Permission::Automation)
        }
        DESKTOP_ACTIONS_MACOS_ADVANCE_DENIED_SCREEN_RECORDING => {
            AdvanceOutcome::Denied(Permission::ScreenRecording)
        }
        DESKTOP_ACTIONS_MACOS_ADVANCE_SYSTEM_EVENTS_UNAVAILABLE => {
            AdvanceOutcome::SystemEventsUnavailable
        }
        DESKTOP_ACTIONS_MACOS_ADVANCE_DISPATCH_FAILED => AdvanceOutcome::DispatchFailed,
        _ => return DesktopActionsMacosRunStep::new(Invalid),
    };
    match run.0.advance(previous_id, outcome) {
        Ok(Some(info)) => DesktopActionsMacosRunStep::claimed(info),
        Ok(None) => DesktopActionsMacosRunStep::new(Finished),
        Err(_) => DesktopActionsMacosRunStep::new(Invalid),
    }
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
    u32::from(!run.0.record_manual(id, result, duration))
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
    match run.0.report() {
        Ok(report) => {
            DesktopActionsJson::result(Ok(serde_json::to_vec(&report).expect("native report")))
        }
        Err(_) => DesktopActionsJson::invalid(),
    }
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
}
