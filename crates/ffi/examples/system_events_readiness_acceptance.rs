#[cfg(target_os = "macos")]
fn main() -> std::process::ExitCode {
    match macos::run() {
        Ok(result) => {
            println!("DESKTOP_ACTIONS_NATIVE_SYSTEM_EVENTS_{result}");
            std::process::ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("System Events readiness acceptance failed: {error}");
            std::process::ExitCode::FAILURE
        }
    }
}

#[cfg(not(target_os = "macos"))]
fn main() {
    println!("DESKTOP_ACTIONS_NATIVE_SYSTEM_EVENTS_UNSUPPORTED_PLATFORM");
}

#[cfg(target_os = "macos")]
mod macos {
    use objc2::rc::autoreleasepool;
    use objc2_app_kit::NSWorkspace;
    use objc2_core_foundation::{CFRunLoop, kCFRunLoopDefaultMode};
    use serde_json::{Value, json};
    use std::error::Error;
    use std::ffi::{CStr, CString, OsStr, c_void};
    use std::os::unix::ffi::OsStrExt;
    use std::path::{Path, PathBuf};
    use std::process::Command;
    use std::sync::mpsc::{self, Sender, TryRecvError};
    use std::time::{Duration, Instant};
    use std::{env, fs, mem};

    type Running = unsafe extern "C" fn() -> u8;
    type Begin = unsafe extern "C" fn(
        *mut c_void,
        Option<unsafe extern "C" fn(*mut c_void, u8)>,
        Option<unsafe extern "C" fn(*mut c_void)>,
    ) -> u64;
    type Waiter = (usize, Sender<(usize, u8)>);

    pub fn run() -> Result<&'static str, Box<dyn Error>> {
        let Some(lease) = env::var_os("NAVI_DESKTOP_ACTIONS_OWNED_SYSTEM_EVENTS") else {
            return Ok("NOT_SELECTED");
        };
        require_owned_vm(lease.to_str().ok_or("Invalid lease identifier")?)?;
        let path = env::args_os()
            .nth(1)
            .ok_or("Supply the source-built libdesktop_actions_ffi.dylib")?;
        let path = CString::new(Path::new(&path).canonicalize()?.as_os_str().as_bytes())?;

        // Keep the library loaded for the lifetime of the probe and its native callbacks.
        let library = unsafe { libc::dlopen(path.as_ptr(), libc::RTLD_NOW | libc::RTLD_FIRST) };
        if library.is_null() {
            return Err("Could not load libdesktop_actions_ffi.dylib".into());
        }
        let running = symbol(library, c"desktop_actions_macos_system_events_is_running")?;
        let begin = symbol(
            library,
            c"desktop_actions_macos_begin_system_events_readiness",
        )?;
        // Both signatures match the readiness exports in the Desktop Actions C ABI.
        let running = unsafe { mem::transmute::<*mut c_void, Running>(running) };
        let begin = unsafe { mem::transmute::<*mut c_void, Begin>(begin) };
        autoreleasepool(|_| check_readiness(running, begin))
    }

    fn require_owned_vm(lease: &str) -> Result<(), Box<dyn Error>> {
        let valid_lease = lease.len() == 36
            && lease.bytes().enumerate().all(|(index, byte)| match index {
                8 | 13 | 18 | 23 => byte == b'-',
                _ => byte.is_ascii_hexdigit(),
            });
        if !valid_lease || unsafe { libc::getuid() == 0 || libc::getuid() != libc::geteuid() } {
            return Err("The probe requires its owned non-root lease".into());
        }

        let selection = PathBuf::from(
            env::var_os("VM_RUNNER_SOURCE_FILES").ok_or("Missing VM Runner source selection")?,
        )
        .canonicalize()?;
        let source = selection.parent().ok_or("Missing source directory")?;
        let workspace = source.parent().ok_or("Missing lease workspace")?;
        let expected_workspace = Path::new("/tmp")
            .canonicalize()?
            .join(format!("workspace-{lease}"));
        if selection.file_name() != Some(OsStr::new(".vm-runner-source-files.json"))
            || source.file_name() != Some(OsStr::new("source"))
            || workspace != expected_workspace
        {
            return Err("The probe requires a captured lease workspace".into());
        }
        let marker: Value = serde_json::from_slice(&fs::read(workspace.join("lease.json"))?)?;
        if marker != json!({"lease": lease}) {
            return Err("The workspace lease must match the requested lease".into());
        }

        let model = Command::new("/usr/sbin/sysctl")
            .args(["-n", "hw.model"])
            .output()?;
        if !model.status.success() || !model.stdout.starts_with(b"VirtualMac") {
            return Err("The probe requires a virtual Mac".into());
        }
        Ok(())
    }

    fn symbol(library: *mut c_void, name: &CStr) -> Result<*mut c_void, Box<dyn Error>> {
        let symbol = unsafe { libc::dlsym(library, name.as_ptr()) };
        if symbol.is_null() {
            return Err(format!("Missing SDK export {}", name.to_string_lossy()).into());
        }
        Ok(symbol)
    }

    fn check_readiness(running: Running, begin: Begin) -> Result<&'static str, Box<dyn Error>> {
        if unsafe { running() } == 1 {
            return Ok("ALREADY_RUNNING");
        }
        let workspace = NSWorkspace::sharedWorkspace();
        if workspace.frontmostApplication().is_none() {
            return Ok("NO_FOREGROUND");
        }

        // Exercise launch preparation on the process main thread with two admitted callers.
        let (send, receive) = mpsc::channel();
        let waiters = [0, 1].map(|index| {
            let waiter: Waiter = (index, send.clone());
            let context = Box::into_raw(Box::new(waiter)).cast();
            unsafe { begin(context, Some(complete), Some(release)) }
        });
        drop(send);
        if waiters.contains(&0) || waiters[0] == waiters[1] {
            return Err("Two distinct readiness callers must be admitted".into());
        }

        let deadline = Instant::now() + Duration::from_secs(8);
        let mut ready = [false; 2];
        loop {
            match receive.try_recv() {
                Ok((index, 1)) if !ready[index] => ready[index] = true,
                Ok(_) => return Err("A readiness caller failed or completed twice".into()),
                Err(TryRecvError::Disconnected) => break,
                Err(TryRecvError::Empty) if Instant::now() < deadline => {
                    CFRunLoop::run_in_mode(unsafe { kCFRunLoopDefaultMode }, 0.01, false);
                }
                Err(TryRecvError::Empty) => return Err("Timed out waiting for readiness".into()),
            }
        }
        if ready != [true; 2] || unsafe { running() } != 1 {
            return Err("Two readiness callers must complete with System Events running".into());
        }
        let foreground = workspace
            .frontmostApplication()
            .ok_or("The graphical foreground application disappeared")?;
        if foreground
            .bundleIdentifier()
            .is_some_and(|bundle| bundle.to_string() == "com.apple.systemevents")
        {
            return Err("System Events unexpectedly became the foreground application".into());
        }
        Ok("COLD_START_CHECKED")
    }

    unsafe extern "C" fn complete(context: *mut c_void, running: u8) {
        let (index, sender) = unsafe { &*context.cast::<Waiter>() };
        let _ = sender.send((*index, running));
    }

    unsafe extern "C" fn release(context: *mut c_void) {
        drop(unsafe { Box::from_raw(context.cast::<Waiter>()) });
    }
}
