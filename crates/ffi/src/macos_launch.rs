use crate::macos::{DesktopActionsCancellationCheck, DesktopActionsNativeDiagnostic};
use crate::run::{DesktopActionsActionRun, NativeClaimError};
use std::ffi::c_void;

/// Releases the host-owned context exactly once on an arbitrary thread.
pub type DesktopActionsLaunchContextRelease = Option<unsafe extern "C" fn(context: *mut c_void)>;

struct LaunchCallback<Completion> {
    context: *mut c_void,
    release: unsafe extern "C" fn(*mut c_void),
    complete: Completion,
}

// The host transfers an owned context and makes it safe to complete and release
// on an arbitrary thread. The pending-step transition admits a single completion.
#[cfg(target_os = "macos")]
unsafe impl<Completion: Send> Send for LaunchCallback<Completion> {}
#[cfg(target_os = "macos")]
unsafe impl<Completion: Sync> Sync for LaunchCallback<Completion> {}

impl<Completion> Drop for LaunchCallback<Completion> {
    fn drop(&mut self) {
        unsafe { (self.release)(self.context) };
    }
}

/// Starts the outstanding macOS application launch on the main thread. Zero
/// means the request was admitted. A result staged for the pending step
/// triggers one completion. The message is null for success; a non-null
/// message is borrowed for the call. Completion may occur before return or
/// on an arbitrary thread. Record the staged outcome after completion.
///
/// One means an invalid or repeated claim. Two means macOS or its main thread
/// is unavailable. Three means cancellation was observed before opening.
/// Nonzero returns leave the instruction outstanding.
///
/// # Safety
/// The run must remain live for the call, and the caller must have completed
/// permission and host approval. Check is synchronous and must return one to
/// proceed. With a release callback, Rust owns the context even on failure
/// and releases it on an arbitrary thread when no longer needed. The context
/// and callbacks must support completion and release on any thread.
/// If release is null, the call returns one without taking ownership.
/// Abandon a cancelled run after this call returns. Destroying the run abandons
/// a pending outcome without withdrawing a submitted AppKit request. A callback
/// already committed to delivery may race destruction. Any callback that uses
/// the run must coordinate that lifetime with the caller.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_begin_application_launch(
    run: *const DesktopActionsActionRun,
    id: u64,
    context: *mut c_void,
    check: DesktopActionsCancellationCheck,
    complete: DesktopActionsNativeDiagnostic,
    release: DesktopActionsLaunchContextRelease,
) -> u32 {
    let Some(release) = release else {
        return 1;
    };
    let callback = LaunchCallback {
        context,
        release,
        complete,
    };
    let (Some(run), Some(_check), Some(_complete)) =
        (unsafe { run.as_ref() }, check, callback.complete)
    else {
        return 1;
    };
    #[cfg(target_os = "macos")]
    let main = objc2::MainThreadMarker::new();
    #[cfg(target_os = "macos")]
    let on_main_thread = Some(main.is_some());
    #[cfg(not(target_os = "macos"))]
    let on_main_thread = None;
    let _method = match run.take_application_launch(id, on_main_thread) {
        Ok(method) => method,
        Err(NativeClaimError::InvalidStep) => return 1,
        Err(NativeClaimError::Unavailable(_)) => return 2,
    };
    #[cfg(target_os = "macos")]
    {
        use desktop_actions::{ActionResult, ErrorCode, Method};
        let Method::LaunchApplication { value } = _method else {
            unreachable!("only application launches are admitted");
        };
        let step = run.native_completion(id);
        let started = crate::macos::application::launch(
            main.expect("application launch requires the main thread"),
            &value,
            || unsafe { _check(context.cast_const()) != 1 },
            move |result| {
                let diagnostic = match &result {
                    ActionResult::Failure { error } => {
                        let error = error.spec();
                        Some((
                            error.code == ErrorCode::InvalidInput,
                            error.diagnostic_message.clone(),
                        ))
                    }
                    _ => None,
                };
                if step.finish(result) {
                    callback.notify(diagnostic);
                }
            },
        );
        if !started {
            run.restore_application_launch(id, value);
            return 3;
        }
        0
    }
    #[cfg(not(target_os = "macos"))]
    unreachable!("claimed application launches require macOS")
}

#[cfg(target_os = "macos")]
impl LaunchCallback<DesktopActionsNativeDiagnostic> {
    fn notify(&self, diagnostic: Option<(bool, String)>) {
        let (warning, bytes, length) = diagnostic
            .as_ref()
            .map_or((0, std::ptr::null(), 0), |(warning, message)| {
                (u32::from(*warning), message.as_ptr(), message.len())
            });
        if let Some(complete) = self.complete {
            unsafe { complete(self.context, warning, bytes, length) };
        }
    }
}

/// Invoked after the request completes or bundle validation rejects it.
pub type DesktopActionsSystemEventsLaunchCompletion =
    Option<unsafe extern "C" fn(context: *mut c_void)>;

/// Returns one for a live System Events process on the macOS main thread.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_actions_macos_system_events_is_running() -> u8 {
    #[cfg(target_os = "macos")]
    if objc2::MainThreadMarker::new().is_some() {
        return u8::from(
            std::panic::catch_unwind(crate::macos::application::system_events_is_running)
                .unwrap_or(false),
        );
    }
    0
}

/// On the main thread, starts opening the system copy of System Events without
/// activating it. Zero admits the request. One rejects invalid callbacks. Two
/// means native opening is unavailable. Three means cancelled before opening.
/// Only an admitted request invokes completion.
///
/// # Safety
/// Call after host approval. The cancellation check runs synchronously and must
/// return one to proceed. With a release callback, Rust takes ownership of the
/// context even on failure. Completion and release may run inline or on any
/// thread. The context and callbacks must be safe to use and release concurrently
/// with host cancellation and must not unwind.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_begin_system_events_launch(
    context: *mut c_void,
    check: DesktopActionsCancellationCheck,
    complete: DesktopActionsSystemEventsLaunchCompletion,
    release: DesktopActionsLaunchContextRelease,
) -> u32 {
    let Some(release) = release else {
        return 1;
    };
    let callback = LaunchCallback {
        context,
        release,
        complete,
    };
    let (Some(_check), Some(_complete)) = (check, callback.complete) else {
        return 1;
    };
    #[cfg(target_os = "macos")]
    {
        let Some(main) = objc2::MainThreadMarker::new() else {
            return 2;
        };
        match std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            crate::macos::application::launch_system_events(
                main,
                || unsafe { _check(context.cast_const()) != 1 },
                move || callback.notify_system_events_launch(),
            )
        })) {
            Ok(true) => 0,
            Ok(false) => 3,
            Err(_) => 2,
        }
    }
    #[cfg(not(target_os = "macos"))]
    2
}

#[cfg(target_os = "macos")]
impl LaunchCallback<DesktopActionsSystemEventsLaunchCompletion> {
    fn notify_system_events_launch(&self) {
        if let Some(complete) = self.complete {
            unsafe { complete(self.context) };
        }
    }
}
