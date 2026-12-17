use crate::macos::{DesktopActionsCancellationCheck, DesktopActionsNativeDiagnostic};
use crate::run::DesktopActionsActionRun;
use desktop_actions_macos::{DispatchError, LaunchDiagnostic};
use std::ffi::c_void;

#[cfg(target_os = "macos")]
use desktop_actions_macos::system_events_readiness;

/// Releases the host-owned context exactly once on an arbitrary thread.
pub type DesktopActionsLaunchContextRelease = Option<unsafe extern "C" fn(context: *mut c_void)>;

struct LaunchCallback<Completion> {
    context: *mut c_void,
    release: unsafe extern "C" fn(*mut c_void),
    complete: Completion,
}

// The host transfers an owned context and makes it safe to complete and release
// on an arbitrary thread. Rust state admits a single completion.
unsafe impl<Completion: Send> Send for LaunchCallback<Completion> {}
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
    let (Some(run), Some(check), Some(_complete)) =
        (unsafe { run.as_ref() }, check, callback.complete)
    else {
        return 1;
    };
    match run.0.begin_application_launch(
        id,
        || unsafe { check(context.cast_const()) != 1 },
        move |diagnostic| callback.notify(diagnostic),
    ) {
        Ok(()) => 0,
        Err(DispatchError::InvalidStep) => 1,
        Err(DispatchError::Unavailable(_)) => 2,
        Err(DispatchError::Cancelled) => 3,
    }
}

impl LaunchCallback<DesktopActionsNativeDiagnostic> {
    fn notify(&self, diagnostic: Option<LaunchDiagnostic<'_>>) {
        let (warning, bytes, length) = diagnostic.map_or((0, std::ptr::null(), 0), |diagnostic| {
            (
                u32::from(diagnostic.warning),
                diagnostic.message.as_ptr(),
                diagnostic.message.len(),
            )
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
    if let Some(main) = objc2::MainThreadMarker::new() {
        return u8::from(system_events_readiness::is_running(main));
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
            desktop_actions_macos::launch_system_events(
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

/// Reports one if System Events is running and zero if readiness failed or
/// this waiter was cancelled.
pub type DesktopActionsSystemEventsReadinessCompletion =
    Option<unsafe extern "C" fn(context: *mut c_void, running: u8)>;

/// Joins the shared System Events readiness attempt on the macOS main thread.
/// Returns a nonzero waiter ID on admission or zero for invalid callbacks or
/// unsupported platform or thread. AppKit discovery and opening are deferred.
/// Every admitted waiter receives exactly one completion.
///
/// # Safety
/// Call after host approval. With a release callback, Rust takes ownership of
/// the context even on rejection. On admission, release follows completion.
/// The context and callbacks must support completion and release on any thread
/// and must not unwind. If release is null, Rust does not take ownership.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn desktop_actions_macos_begin_system_events_readiness(
    context: *mut c_void,
    complete: DesktopActionsSystemEventsReadinessCompletion,
    release: DesktopActionsLaunchContextRelease,
) -> u64 {
    let Some(release) = release else {
        return 0;
    };
    let callback = LaunchCallback {
        context,
        release,
        complete,
    };
    if callback.complete.is_none() {
        return 0;
    }
    #[cfg(target_os = "macos")]
    if let Some(main) = objc2::MainThreadMarker::new() {
        return system_events_readiness::begin(main, move |ready| {
            callback.notify_system_events_readiness(ready);
        });
    }
    0
}

/// Cancels one readiness waiter from any thread. Runs completion with zero if
/// this call removes the waiter. A completion already committed to delivery
/// may race cancellation. Unknown and completed IDs have no effect.
#[unsafe(no_mangle)]
pub extern "C" fn desktop_actions_macos_cancel_system_events_readiness(waiter: u64) {
    #[cfg(target_os = "macos")]
    system_events_readiness::cancel(waiter);
    #[cfg(not(target_os = "macos"))]
    let _ = waiter;
}

#[cfg(target_os = "macos")]
impl LaunchCallback<DesktopActionsSystemEventsReadinessCompletion> {
    fn notify_system_events_readiness(&self, ready: bool) {
        if let Some(complete) = self.complete {
            unsafe { complete(self.context, u8::from(ready)) };
        }
    }
}
