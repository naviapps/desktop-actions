//! C ABI for desktop action value and bounded execution reducers.
mod macos;
#[cfg(target_os = "macos")]
mod macos_keys;
mod macos_launch;
mod result;
mod run;
mod sequence;
mod subprocess;
use desktop_actions::{
    ActionInput, ActionKind, ActionRequest, CodecError, CodecErrorCode, ExecutionPool,
    InputDescriptor, InputParameter, Plan, Platform, Step, Terminal, catalog,
};
use std::{ffi::c_void, sync::Mutex};

/// Native ABI version shared by the C header and its consumers.
pub const DESKTOP_ACTIONS_ABI_VERSION: u32 = 23u32;

pub const DESKTOP_ACTIONS_INSPECT_ACTION_PLAN: u32 = 0;
pub const DESKTOP_ACTIONS_INSPECT_KIND_PLAN: u32 = 1;
pub const DESKTOP_ACTIONS_INSPECT_ACTION_METADATA: u32 = 2;
pub const DESKTOP_ACTIONS_INSPECT_KIND_METADATA: u32 = 3;
pub const DESKTOP_ACTIONS_INSPECT_STEPS_METADATA: u32 = 4;

/// Owned immutable UTF-8 JSON or error text. Views are borrowed until destruction.
pub struct DesktopActionsJson {
    code: u32,
    version: Option<i64>,
    data: Vec<u8>,
}
/// Code 0 carries canonical JSON. Codes 1, 2 and 3 carry UTF-8 diagnostic text
/// for invalid data, an unsupported envelope version and an unknown action.
/// Version is meaningful only when has_version is nonzero. Copy bytes before
/// destroying the owner. Callers never free the borrowed data pointer.
#[repr(C)]
pub struct DesktopActionsJsonView {
    pub code: u32,
    pub has_version: u32,
    pub version: i64,
    pub data: *const u8,
    pub length: usize,
}
impl DesktopActionsJson {
    fn result(value: Result<Vec<u8>, CodecError>) -> *mut Self {
        let value = match value {
            Ok(data) => Self {
                code: 0,
                version: None,
                data,
            },
            Err(error) => Self {
                code: error.code as u32,
                version: error.version,
                data: error.message.into_bytes(),
            },
        };
        Box::into_raw(Box::new(value))
    }
    fn invalid() -> *mut Self {
        Self::result(Err(invalid_input()))
    }
    /// Processes a borrowed C input and returns its owned JSON or diagnostic.
    ///
    /// The caller guarantees the accepted byte range is readable and immutable.
    unsafe fn with_input(
        data: *const u8,
        length: usize,
        transform: impl FnOnce(&[u8]) -> Result<Vec<u8>, CodecError>,
    ) -> *mut Self {
        Self::result(
            unsafe { input_bytes(data, length) }
                .ok_or_else(invalid_input)
                .and_then(transform),
        )
    }
}

fn invalid_data(message: impl ToString) -> CodecError {
    CodecError {
        code: CodecErrorCode::InvalidData,
        version: None,
        message: message.to_string(),
    }
}

fn invalid_input() -> CodecError {
    invalid_data("Invalid C input.")
}

/// Borrows a nonempty input for the duration of an ABI call.
/// The caller guarantees the accepted range is readable and immutable.
unsafe fn input_bytes<'a>(data: *const u8, length: usize) -> Option<&'a [u8]> {
    if data.is_null() || length == 0 || length > isize::MAX as usize {
        return None;
    }
    Some(unsafe { std::slice::from_raw_parts(data, length) })
}

/// The catalog derives supportedPlatforms from Rust plans. Entries do not
/// validate caller input, permissions, installed targets or successful effects.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_actions_catalog() -> *mut DesktopActionsJson {
    #[derive(serde::Serialize)]
    #[serde(rename_all = "camelCase")]
    struct Entry<'a> {
        #[serde(flatten)]
        descriptor: &'a desktop_actions::ActionDescriptor,
        supported_platforms: Vec<Platform>,
    }
    let entries: Vec<_> = catalog()
        .iter()
        .map(|descriptor| Entry {
            descriptor,
            supported_platforms: descriptor.name.supported_platforms(),
        })
        .collect();
    DesktopActionsJson::result(Ok(
        serde_json::to_vec(&entries).expect("valid embedded catalog")
    ))
}
/// The host supplies shortcut catalogs and directory observations for evaluation.
///
/// # Safety
/// Input must be readable for length bytes. This boundary performs no native effects.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_text_input_evaluate(
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe {
        desktop_actions_text_input_evaluate_with_directory_lookup(
            data,
            length,
            std::ptr::null(),
            None,
        )
    }
}

/// Observes a normalized folder path. Return zero for unavailable, nonzero for available.
/// The UTF-8 bytes are borrowed for the duration of the callback.
pub type DesktopActionsDirectoryLookup =
    Option<unsafe extern "C" fn(context: *const c_void, path: *const u8, length: usize) -> u8>;

/// The optional lookup runs synchronously at most once, on the calling thread.
/// It runs only for a valid folder request with no explicit directory observation.
///
/// # Safety
/// Input must be readable and immutable for length bytes until return. The callback and
/// its context must be valid for the call. No pointers are retained.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_text_input_evaluate_with_directory_lookup(
    data: *const u8,
    length: usize,
    context: *const c_void,
    lookup: DesktopActionsDirectoryLookup,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            serde_json::from_slice::<desktop_actions::TextInputRequest>(bytes)
                .ok()
                .and_then(|request| {
                    request.evaluate_with_directory_lookup(|path| {
                        lookup.map(|lookup| lookup(context, path.as_ptr(), path.len()) != 0)
                    })
                })
                .map(|evaluation| serde_json::to_vec(&evaluation).expect("valid input evaluation"))
                .ok_or_else(invalid_input)
        })
    }
}

/// # Safety
/// Input must be readable for length bytes. Envelope is zero for a bare action, one for a v1 envelope.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_action_normalize(
    data: *const u8,
    length: usize,
    envelope: u32,
) -> *mut DesktopActionsJson {
    if envelope > 1 {
        return DesktopActionsJson::invalid();
    }
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            if envelope == 0 {
                ActionRequest::decode(bytes).map(|v| v.encode())
            } else {
                ActionRequest::decode_envelope(bytes).map(|v| v.encode_envelope())
            }
        })
    }
}
/// # Safety
/// Input must be readable for length bytes and contain tagged ActionInput JSON.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_input_normalize(
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            ActionInput::decode(bytes).map(|v| serde_json::to_vec(&v).expect("normalized input"))
        })
    }
}

/// Returns the same normalized text as the standalone string input codec,
/// encoded as a JSON string.
///
/// # Safety
/// Input must be readable for length bytes and contain UTF-8 text.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_string_input_normalize(
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            let normalized = normalized_string_input(bytes)?;
            Ok(serde_json::to_vec(normalized).expect("normalized string input"))
        })
    }
}

fn normalized_string_input(bytes: &[u8]) -> Result<&str, CodecError> {
    let input = std::str::from_utf8(bytes).map_err(|_| invalid_input())?;
    ActionInput::normalized_text(input)
}

/// The normalized text's byte range in the original UTF-8 input.
#[repr(C)]
pub struct DesktopActionsStringInputRange {
    /// Zero on success, one for invalid input or blank text.
    pub code: u32,
    /// Byte offset and length are both zero on failure.
    pub offset: usize,
    pub length: usize,
}

/// Locates the same normalized text as the standalone string input codec.
/// The result owns no memory and retains no pointers.
///
/// # Safety
/// Input must be readable and immutable for length bytes until return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_string_input_range(
    data: *const u8,
    length: usize,
) -> DesktopActionsStringInputRange {
    let normalized =
        unsafe { input_bytes(data, length) }.and_then(|bytes| normalized_string_input(bytes).ok());
    match normalized {
        Some(text) => DesktopActionsStringInputRange {
            code: 0,
            offset: text.as_ptr().addr() - data.addr(),
            length: text.len(),
        },
        None => DesktopActionsStringInputRange {
            code: CodecErrorCode::InvalidData as u32,
            offset: 0,
            length: 0,
        },
    }
}

/// # Safety
/// Input must be readable for length bytes. Kind is zero for an input parameter
/// and one for an input descriptor.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_input_metadata_normalize(
    data: *const u8,
    length: usize,
    kind: u32,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| match kind {
            0 => InputParameter::decode(bytes)
                .map(|value| serde_json::to_vec(&value).expect("normalized input parameter")),
            1 => InputDescriptor::decode(bytes)
                .map(|value| serde_json::to_vec(&value).expect("normalized input descriptor")),
            _ => Err(invalid_input()),
        })
    }
}
fn platform(value: u32) -> Option<Platform> {
    match value {
        0 => Some(Platform::Macos),
        1 => Some(Platform::Windows),
        _ => None,
    }
}
fn catalog_kind(bytes: &[u8]) -> Result<ActionKind, CodecError> {
    let identifier = std::str::from_utf8(bytes).map_err(|_| invalid_input())?;
    ActionKind::from_identifier(identifier).ok_or_else(|| CodecError {
        code: CodecErrorCode::UnknownAction,
        version: None,
        message: "Unknown action identifier.".into(),
    })
}

/// Inspects native plans without querying permissions or performing effects.
/// Platform 0 selects macOS and 1 selects Windows. The mode determines the input:
/// ACTION takes bare action JSON, KIND takes a UTF-8 catalog identifier, and STEPS
/// takes a JSON array of plan steps. PLAN returns ordered steps and metadata,
/// while METADATA returns availability and permission metadata alone. An empty
/// step array means that the action is unsupported on the selected platform.
///
/// # Safety
/// Input must be readable for length bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_inspect(
    data: *const u8,
    length: usize,
    target: u32,
    mode: u32,
) -> *mut DesktopActionsJson {
    let Some(platform) = platform(target) else {
        return DesktopActionsJson::invalid();
    };
    unsafe {
        DesktopActionsJson::with_input(data, length, |bytes| {
            let plan = match mode {
                DESKTOP_ACTIONS_INSPECT_ACTION_PLAN | DESKTOP_ACTIONS_INSPECT_ACTION_METADATA => {
                    Plan::for_action(&ActionRequest::decode(bytes)?, platform)
                }
                DESKTOP_ACTIONS_INSPECT_KIND_PLAN | DESKTOP_ACTIONS_INSPECT_KIND_METADATA => {
                    Plan::for_kind(catalog_kind(bytes)?, platform)
                }
                DESKTOP_ACTIONS_INSPECT_STEPS_METADATA => {
                    let steps = serde_json::from_slice::<Vec<Step>>(bytes).map_err(invalid_data)?;
                    Plan::from_steps(steps, platform)
                }
                _ => return Err(invalid_input()),
            };
            let json = match mode {
                DESKTOP_ACTIONS_INSPECT_ACTION_PLAN | DESKTOP_ACTIONS_INSPECT_KIND_PLAN => {
                    serde_json::to_vec(&plan)
                }
                _ => serde_json::to_vec(&plan.metadata),
            };
            Ok(json.expect("finite native plan"))
        })
    }
}

/// Returns one when the bare action can be planned for the target platform,
/// zero for invalid or unsupported input. Platform 0 selects macOS and 1 selects
/// Windows. This builds no instructions, queries no permissions and performs no effects.
///
/// # Safety
/// Input must be readable for length bytes.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_action_is_executable(
    data: *const u8,
    length: usize,
    target: u32,
) -> u32 {
    let Some(platform) = platform(target) else {
        return 0;
    };
    u32::from(
        unsafe { input_bytes(data, length) }
            .and_then(|bytes| ActionRequest::decode(bytes).ok())
            .is_some_and(|action| Plan::is_action_executable(&action, platform)),
    )
}
/// # Safety
/// Owner must be live for this call and for all uses of returned bytes. Null produces an empty error view.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_json_view(
    owner: *const DesktopActionsJson,
) -> DesktopActionsJsonView {
    match unsafe { owner.as_ref() } {
        Some(value) => DesktopActionsJsonView {
            code: value.code,
            has_version: u32::from(value.version.is_some()),
            version: value.version.unwrap_or(0),
            data: value.data.as_ptr(),
            length: value.data.len(),
        },
        None => DesktopActionsJsonView {
            code: 1,
            has_version: 0,
            version: 0,
            data: std::ptr::null(),
            length: 0,
        },
    }
}
/// # Safety
/// Owner must be null or exclusively owned, with no live views or concurrent calls remaining.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_json_destroy(owner: *mut DesktopActionsJson) {
    if !owner.is_null() {
        drop(unsafe { Box::from_raw(owner) });
    }
}
#[unsafe(no_mangle)]
pub extern "C" fn desktop_actions_abi_version() -> u32 {
    DESKTOP_ACTIONS_ABI_VERSION
}
/// Owned execution pool. Terminal codes are 0 for no delivery, 1 for completed,
/// 2 for cancelled and 3 for timed out.
pub struct DesktopActionsExecutionPool(Mutex<ExecutionPool>);

impl DesktopActionsExecutionPool {
    /// A non-null pointer must refer to a live pool.
    unsafe fn with<T: Default>(
        pool: *const Self,
        operation: impl FnOnce(&mut ExecutionPool) -> T,
    ) -> T {
        unsafe { pool.as_ref() }.map_or_else(T::default, |pool| {
            operation(&mut pool.0.lock().unwrap_or_else(|error| error.into_inner()))
        })
    }
}

/// The maximum and timeout in nanoseconds must both be positive. Invalid policy
/// returns null.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_actions_execution_create(
    maximum: usize,
    timeout_ns: u64,
) -> *mut DesktopActionsExecutionPool {
    ExecutionPool::new(maximum, timeout_ns).map_or(std::ptr::null_mut(), |pool| {
        Box::into_raw(Box::new(DesktopActionsExecutionPool(Mutex::new(pool))))
    })
}
/// # Safety
/// Pool must be live; concurrent calls are serialized internally. No callbacks occur under lock.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_reserve(
    pool: *const DesktopActionsExecutionPool,
    now_ns: u64,
    interactive: u32,
) -> u64 {
    unsafe {
        DesktopActionsExecutionPool::with(pool, |pool| pool.reserve(now_ns, interactive != 0))
    }
    .unwrap_or_default()
}
/// # Safety
/// Pool must be live. The deadline is in nanoseconds. Zero means no deadline
/// (interactive or already terminal).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_deadline(
    pool: *const DesktopActionsExecutionPool,
    id: u64,
) -> u64 {
    unsafe { DesktopActionsExecutionPool::with(pool, |pool| pool.deadline(id)) }.unwrap_or_default()
}
/// # Safety
/// Pool must be live. Returns a winning terminal code: 0 none, 2 cancelled,
/// 3 timed out. Capacity remains held until actual worker completion.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_cancel(
    pool: *const DesktopActionsExecutionPool,
    id: u64,
    now_ns: u64,
) -> u32 {
    unsafe { DesktopActionsExecutionPool::with(pool, |pool| pool.cancel(id, now_ns)) }
        .map_or(0, |terminal| terminal as u32)
}
/// # Safety
/// Pool must be live. Returns 3 only when timeout claims terminal delivery.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_timeout(
    pool: *const DesktopActionsExecutionPool,
    id: u64,
    now_ns: u64,
) -> u32 {
    if unsafe { DesktopActionsExecutionPool::with(pool, |pool| pool.timeout(id, now_ns)) } {
        Terminal::TimedOut as u32
    } else {
        0
    }
}
/// # Safety
/// Pool must be live. One means terminal delivery has not yet been claimed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_active(
    pool: *const DesktopActionsExecutionPool,
    id: u64,
) -> u32 {
    u32::from(unsafe { DesktopActionsExecutionPool::with(pool, |pool| pool.is_active(id)) })
}
/// # Safety
/// Pool must be live. Releases actual worker capacity once. Returns 0 for a prior
/// delivery/missing id, 1 for completion, 3 for completion at or after its deadline.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_finish(
    pool: *const DesktopActionsExecutionPool,
    id: u64,
    now_ns: u64,
) -> u32 {
    unsafe { DesktopActionsExecutionPool::with(pool, |pool| pool.finish(id, now_ns)) }
        .map_or(0, |terminal| terminal as u32)
}
/// # Safety
/// Pool must be null or exclusively owned; no concurrent calls may be in progress.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_execution_destroy(pool: *mut DesktopActionsExecutionPool) {
    if !pool.is_null() {
        drop(unsafe { Box::from_raw(pool) })
    }
}
