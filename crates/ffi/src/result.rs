use crate::{DesktopActionsJson, invalid_data, invalid_input};
use desktop_actions::{ActionError, ActionExecutionReport, ActionResult, Attempt, CodecError};
use serde::{Serialize, de::DeserializeOwned};

fn canonical<T: DeserializeOwned + Serialize>(bytes: &[u8]) -> Result<Vec<u8>, CodecError> {
    let value: T = serde_json::from_slice(bytes).map_err(invalid_data)?;
    serde_json::to_vec(&value).map_err(invalid_data)
}
/// # Safety
/// Input must be readable for length bytes. Kind 0: error, 1: result, 2: attempt,
/// 3: outcome. Original bytes are validated before canonicalization, including
/// duplicate fields and all nested model invariants. No native effects occur.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_result_normalize(
    data: *const u8,
    length: usize,
    kind: u32,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| match kind {
            0 => canonical::<ActionError>(bytes),
            1 => canonical::<ActionResult>(bytes),
            2 => canonical::<Attempt>(bytes),
            3 => canonical::<ActionExecutionReport>(bytes),
            _ => Err(invalid_input()),
        })
    }
}
/// # Safety
/// Input must be readable for length bytes and contain ErrorSpec JSON or an
/// object with an appleScriptFailure field. That field contains an object with
/// appleScriptErrorNumber and message fields. Omit unavailable values. The
/// factory classifies the native failure and supplies default diagnostics.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_error_create(
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            let value = ActionError::decode_factory(bytes).map_err(invalid_data)?;
            serde_json::to_vec(&value).map_err(invalid_data)
        })
    }
}
/// # Safety
/// Input must be readable for length bytes and contain an array of valid attempts.
/// The final result is derived in Rust. An empty internal history records an
/// explicit internal failure; decoding an empty serialized outcome remains invalid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_report_create(
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            let attempts = serde_json::from_slice::<Vec<Attempt>>(bytes).map_err(invalid_data)?;
            serde_json::to_vec(&ActionExecutionReport::new(attempts)).map_err(invalid_data)
        })
    }
}
