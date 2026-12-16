use crate::macos::DesktopActionsNativeDiagnostic;
use crate::run::{DesktopActionsActionRun, NativeClaimError};
use crate::{DesktopActionsJson, invalid_input};
use std::ffi::c_void;

#[cfg(target_os = "macos")]
mod macos;

/// Single-use control for one native child. Cancellation may race with execution.
pub struct DesktopActionsSubprocess {
    #[cfg(target_os = "macos")]
    native: macos::Control,
}

/// Returns null when the control cannot be created or the host is not macOS.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_actions_macos_subprocess_create() -> *mut DesktopActionsSubprocess {
    #[cfg(target_os = "macos")]
    if let Ok(native) = macos::Control::new() {
        return Box::into_raw(Box::new(DesktopActionsSubprocess { native }));
    }
    std::ptr::null_mut()
}

/// Cancels a pending or running child. This call never waits for process exit.
///
/// # Safety
/// A non-null control must be live and must not be destroyed during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_subprocess_cancel(
    _control: *const DesktopActionsSubprocess,
) {
    #[cfg(target_os = "macos")]
    if let Some(control) = unsafe { _control.as_ref() } {
        control.native.cancel();
    }
}

/// Performs the outstanding macOS AppleScript or screen capture instruction once.
/// Call on a blocking worker. The child is reaped before the outcome is ready.
/// Zero means the native outcome is ready to record. One means an invalid,
/// stale, or repeated claim. Two means the OS is unsupported, with the instruction
/// still outstanding. A null control stages a launch failure without starting a child.
/// A cancelled outcome can be discarded by abandoning the run.
///
/// # Safety
/// The run must be live. Call after permission and host approval for this step.
/// A non-null control must be live and unused and may be cancelled concurrently.
/// Supplied callbacks and context must be valid for this call. Nothing is retained.
/// Callbacks run without the run lock. Do not destroy the run or control during
/// this synchronous operation or its callbacks.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_perform_subprocess_step(
    run: *const DesktopActionsActionRun,
    id: u64,
    _control: *const DesktopActionsSubprocess,
    context: *mut c_void,
    diagnostic: DesktopActionsNativeDiagnostic,
) -> u32 {
    let Some(run) = (unsafe { run.as_ref() }) else {
        return 1;
    };
    let report = |message: &str| {
        if let Some(diagnostic) = diagnostic {
            unsafe { diagnostic(context, 0, message.as_ptr(), message.len()) };
        }
    };
    let _method = match run.take_subprocess_step(id) {
        Ok(method) => method,
        Err(NativeClaimError::InvalidStep) => return 1,
        Err(NativeClaimError::Unavailable(message)) => {
            report(message);
            return 2;
        }
    };
    #[cfg(target_os = "macos")]
    {
        let control = unsafe { _control.as_ref() }.map(|control| &control.native);
        let result = macos::action::perform_step(control, _method, report);
        run.finish_native_step(id, result);
        0
    }
    #[cfg(not(target_os = "macos"))]
    unreachable!("claimed subprocess steps require macOS")
}

/// Runs one literal absolute executable with inherited environment and working
/// directory. The request selects a single bounded capture or discards output.
/// The `shortcuts` capture takes no arguments and runs `list`, returning sorted
/// `shortcutNames` on success. Captured process output is never returned verbatim.
/// Cancellation, timeout or capture failure reaps the owned child before returning.
/// Call on a blocking worker. Returns an owned JSON outcome without command text.
///
/// # Safety
/// The control must be live, unused and remain live for this call. The request
/// bytes must be readable and immutable for the specified length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_subprocess_run(
    _control: *const DesktopActionsSubprocess,
    data: *const u8,
    length: usize,
) -> *mut DesktopActionsJson {
    unsafe {
        DesktopActionsJson::with_input(data, length, |_bytes| {
            #[cfg(target_os = "macos")]
            if let Some(control) = _control.as_ref()
                && let Ok(request) = serde_json::from_slice::<macos::Request>(_bytes)
                && let Some(result) = control.native.run(request)
            {
                return serde_json::to_vec(&result).map_err(|_| invalid_input());
            }
            Err(invalid_input())
        })
    }
}

/// # Safety
/// A non-null control must come from create, have no ongoing calls and be
/// destroyed exactly once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_subprocess_destroy(
    control: *mut DesktopActionsSubprocess,
) {
    if !control.is_null() {
        drop(unsafe { Box::from_raw(control) });
    }
}
