//! Blocking workers for macOS subprocess actions and Shortcuts discovery.

use crate::run::{ActionRun, DispatchError};
use serde::{Deserialize, Serialize};
#[cfg(target_os = "macos")]
use std::path::Path;
use std::time::Duration;

#[cfg(target_os = "macos")]
mod native;

#[cfg(target_os = "macos")]
pub use native::Control;

/// A subprocess control is only available on macOS.
#[cfg(not(target_os = "macos"))]
pub struct Control {
    _unavailable: std::convert::Infallible,
}

#[derive(Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
enum Capture {
    None,
    Shortcuts,
    AppleScriptError,
}

/// Selects a literal executable, its arguments and one bounded output capture.
#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Request {
    executable: String,
    arguments: Vec<String>,
    capture: Capture,
    maximum_output_bytes: usize,
    timeout_nanoseconds: Option<u64>,
}

impl Request {
    /// Requests the fixed Shortcuts `list` command with bounded output and time.
    pub fn shortcuts(
        executable: impl Into<String>,
        maximum_output_bytes: usize,
        timeout: Duration,
    ) -> Self {
        Self {
            executable: executable.into(),
            arguments: Vec::new(),
            capture: Capture::Shortcuts,
            maximum_output_bytes,
            timeout_nanoseconds: Some(u64::try_from(timeout.as_nanos()).unwrap_or(u64::MAX)),
        }
    }

    #[cfg(target_os = "macos")]
    fn valid(&self) -> bool {
        Path::new(&self.executable).is_absolute()
            && !self.executable.contains('\0')
            && self
                .arguments
                .iter()
                .all(|argument| !argument.contains('\0'))
            && (self.capture != Capture::Shortcuts || self.arguments.is_empty())
            && (self.capture == Capture::None) == (self.maximum_output_bytes == 0)
    }
}

/// How the child or its capture ended.
#[derive(Clone, Copy, Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum Status {
    Exited,
    Signaled,
    Cancelled,
    TimedOut,
    OutputLimitExceeded,
    ExecutionFailed,
    Unavailable,
    InvalidOutput,
}

/// Process outcome with any captured data reduced to names or an error number.
#[derive(Debug, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Outcome {
    pub status: Status,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub termination_status: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub shortcut_names: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error_number: Option<i64>,
}

impl From<Status> for Outcome {
    fn from(status: Status) -> Self {
        Self {
            status,
            termination_status: None,
            shortcut_names: None,
            error_number: None,
        }
    }
}

impl ActionRun {
    /// Performs and stages the outstanding AppleScript or screen capture step.
    ///
    /// Call on a blocking worker after host approval and permission checks.
    /// The control may be cancelled concurrently. With no control, the step
    /// stages a launch failure. A cancelled caller may abandon the staged result.
    pub fn perform_subprocess(
        &self,
        id: u64,
        control: Option<&Control>,
        diagnostic: impl Fn(&str),
    ) -> Result<(), DispatchError> {
        let method = self.take_subprocess_step(id)?;
        #[cfg(target_os = "macos")]
        {
            let result = native::action::perform_step(control, method, diagnostic);
            self.finish_native_step(id, result);
            Ok(())
        }
        #[cfg(not(target_os = "macos"))]
        {
            let _ = (method, control, diagnostic);
            unreachable!("claimed subprocess steps require macOS")
        }
    }
}
