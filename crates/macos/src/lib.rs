//! Native macOS desktop-action workers shared by Rust and C consumers.

mod launch;
#[cfg(target_os = "macos")]
mod macos_keys;
mod native;
mod run;
pub mod subprocess;
#[cfg(any(target_os = "macos", test))]
pub mod system_events_readiness;

pub use launch::LaunchDiagnostic;
#[cfg(target_os = "macos")]
pub use launch::launch_system_events;
pub use run::{
    ActionRun, AdvanceOutcome, ClaimedStep, Dispatch, DispatchError, RunReport, StepInfo,
};

use desktop_actions::{ActionError, ActionResult, ErrorCode, ErrorSpec, Permission};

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
        .expect("valid native action error"),
    )
}
