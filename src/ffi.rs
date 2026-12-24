//! C entry for an app that links `libpai_sho.a` and runs the process in the app.
//! One process per app. The socket is still opened so other tools can talk to
//! it. The iOS app does not have to use the socket. No tun is opened. Peers'
//! ports bind at 127.0.0.1, on macOS as on iOS, because a sandboxed app cannot
//! add loopback addresses.

use std::ffi::{c_char, c_int, CStr};
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::thread;
use std::time::Duration;

static RUNNING: AtomicBool = AtomicBool::new(false);

fn c_str(ptr: *const c_char) -> Option<String> {
    if ptr.is_null() {
        return None;
    }
    Some(
        unsafe { CStr::from_ptr(ptr) }
            .to_string_lossy()
            .into_owned(),
    )
}

/// Raise how many files this process may have open. macOS and iOS start an app
/// at 256, and each peer port and each connection takes one. 10240 is for a
/// system that allows no more than that per process.
#[cfg(unix)]
fn raise_open_files() {
    let mut limit = libc::rlimit {
        rlim_cur: 0,
        rlim_max: 0,
    };
    if unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut limit) } != 0 {
        return;
    }
    let before = limit.rlim_cur;
    for want in [65536, 10240] {
        limit.rlim_cur = limit.rlim_max.min(want);
        if limit.rlim_cur <= before || unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &limit) } == 0
        {
            return;
        }
    }
    tracing::warn!("open files stay limited to {before}");
}

/// Start the process on a background thread. Returns 0 when the thread is
/// spawned, -1 when `host` or `socket_path` is missing or `host` is not an IP,
/// -2 when a process is already running. `key_path` may be null, in which case
/// the process uses its usual key path.
#[no_mangle]
pub extern "C" fn pai_sho_start(
    host: *const c_char,
    socket_path: *const c_char,
    key_path: *const c_char,
) -> c_int {
    let Some(host) = c_str(host) else {
        return -1;
    };
    let Some(socket_path) = c_str(socket_path) else {
        return -1;
    };
    let Ok(host) = host.parse::<IpAddr>() else {
        return -1;
    };
    let key_path = c_str(key_path).map(PathBuf::from);
    if RUNNING.swap(true, Ordering::SeqCst) {
        return -2;
    }
    #[cfg(unix)]
    raise_open_files();
    let spawned = thread::Builder::new()
        .name("pai-sho".into())
        .spawn(move || {
            let runtime = match tokio::runtime::Runtime::new() {
                Ok(runtime) => runtime,
                Err(e) => {
                    tracing::error!("pai_sho_start runtime: {e}");
                    RUNNING.store(false, Ordering::SeqCst);
                    return;
                }
            };
            let result = runtime.block_on(crate::daemon::run(
                host,
                PathBuf::from(&socket_path).as_path(),
                Vec::new(),
                Vec::new(),
                key_path,
                None,
                None,
                None,
                None,
                None,
                true,
            ));
            if let Err(e) = result {
                tracing::error!("pai_sho_start: {e}");
            }
            // Close every listener before a new start can run, so a peer's
            // port gets its number back rather than finding it still held.
            runtime.shutdown_timeout(Duration::from_secs(1));
            RUNNING.store(false, Ordering::SeqCst);
        });
    match spawned {
        Ok(_) => 0,
        Err(e) => {
            tracing::error!("pai_sho_start thread: {e}");
            RUNNING.store(false, Ordering::SeqCst);
            -1
        }
    }
}

/// Ask the process started by `pai_sho_start` to stop.
#[no_mangle]
pub extern "C" fn pai_sho_stop() {
    crate::daemon::request_shutdown();
}

/// 1 while a process started by `pai_sho_start` is running, else 0.
#[no_mangle]
pub extern "C" fn pai_sho_running() -> c_int {
    RUNNING.load(Ordering::SeqCst) as c_int
}
