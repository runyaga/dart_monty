// Adapts Dart API DL and monty-proto 1.6.0 worker::dispatch_frame to owned native threads.
use monty_proto::worker::{HandleOutcome, Worker, dispatch_frame};
use monty_types::{BASELINE_MEMORY, LIVE_MEMORY};
use std::{
    collections::HashMap,
    panic::{AssertUnwindSafe, catch_unwind},
    slice::from_raw_parts,
    sync::{
        Arc, LazyLock, Mutex,
        atomic::{AtomicBool, AtomicU8, Ordering::Relaxed},
        mpsc::{SyncSender, sync_channel},
    },
    thread::Builder,
};
// The included source preserves private-layout access for the worker ABI tests.
#[cfg(test)]
include!("../../dart_port/src/lib.rs");
#[cfg(not(test))]
#[path = "../../dart_port/src/lib.rs"]
mod dart_port;
#[cfg(not(test))]
use dart_port::{init, is_initialized, post};
#[cfg(not(test))]
use std::ffi::c_void;
#[unsafe(no_mangle)]
unsafe extern "C" fn dmn_init(data: *const c_void) -> i64 {
    // SAFETY: the caller supplies the SDK API DL table for the process lifetime.
    unsafe {
        init(data, || {
            BASELINE_MEMORY.fetch_min(LIVE_MEMORY.load(Relaxed), Relaxed);
        })
    }
}

struct Session {
    tx: SyncSender<Option<Vec<u8>>>,
    ending: AtomicU8,
    busy: AtomicBool,
}
type Registry = (i64, HashMap<i64, Arc<Session>>);
static SESSIONS: LazyLock<Mutex<Registry>> = LazyLock::new(|| Mutex::new((0, HashMap::new())));

fn allocate(session: Arc<Session>) -> Option<i64> {
    let mut registry = SESSIONS.lock().ok()?;
    registry.0 = registry.0.checked_add(1)?;
    let id = registry.0;
    registry.1.insert(id, session);
    Some(id)
}
#[unsafe(no_mangle)]
extern "C" fn dmn_open(port: i64) -> i64 {
    ffi(|| {
        if port <= 0 || !is_initialized() {
            return None;
        }
        let (tx, rx) = sync_channel(1);
        let session = Arc::new(Session {
            tx,
            ending: AtomicU8::new(0),
            busy: AtomicBool::new(false),
        });
        let id = allocate(session.clone())?;
        #[cfg(not(test))]
        let spawn = Builder::spawn;
        #[cfg(test)]
        let spawn = hooks::spawn;
        let spawned = spawn(Builder::new().stack_size(256 * 1024 * 1024), move || {
            let mut child = Worker::default();
            #[cfg(test)]
            hooks::entered();
            while let Ok(Some(request)) = rx.recv() {
                if session.ending.load(Relaxed) != 0 {
                    break;
                }
                let (reply, outcome) = catch_unwind(AssertUnwindSafe(|| {
                    #[cfg(test)]
                    let active = hooks::active();
                    let result = dispatch_frame(&mut child, &request);
                    #[cfg(test)]
                    drop(active);
                    result
                }))
                .unwrap_or_else(|_| {
                    let mut reply = Vec::new();
                    let _ = monty_proto::write_frame(&mut reply, &child.fatal_event("native turn panicked"));
                    (reply, HandleOutcome::Fatal)
                });
                drop(request);
                if outcome != HandleOutcome::Continue {
                    session.ending.store(2, Relaxed);
                }
                let delivered = reply.is_empty() || post(port, 0, Some(&reply));
                let code = outcome as i64;
                drop(reply);
                if !delivered {
                    session.ending.store(2, Relaxed);
                }
                // The outcome permits the next dispatch after both turn buffers are released.
                session.busy.store(false, Relaxed);
                if delivered && !post(port, code, None) {
                    session.ending.store(2, Relaxed);
                }
                if session.ending.load(Relaxed) != 0 {
                    break;
                }
            }
            drop(child);
            #[cfg(test)]
            hooks::released();
            drop(rx);
            if let Ok(mut registry) = SESSIONS.lock() {
                registry.1.remove(&id);
            }
            drop(session);
            post(port, 3, None);
        });
        if spawned.is_err() {
            SESSIONS.lock().ok()?.1.remove(&id);
            return None;
        }
        Some(id)
    })
}
#[unsafe(no_mangle)]
unsafe extern "C" fn dmn_dispatch(id: i64, data: *const u8, len: usize) -> i64 {
    ffi(|| {
        if len > usize::try_from(monty_proto::MAX_FRAME_LEN).ok()?.checked_add(4)? || (len > 0 && data.is_null()) {
            return None;
        }
        let request = if len == 0 {
            Vec::new()
        } else {
            // SAFETY: the caller supplies len readable bytes until this call returns.
            unsafe { from_raw_parts(data, len) }.to_vec()
        };
        let registry = SESSIONS.lock().ok()?;
        let session = registry.1.get(&id)?;
        if session.ending.load(Relaxed) != 0 || session.busy.swap(true, Relaxed) {
            return None;
        }
        if session.tx.try_send(Some(request)).is_err() {
            session.busy.store(false, Relaxed);
            return None;
        }
        Some(0)
    })
}
fn ffi(f: impl FnOnce() -> Option<i64>) -> i64 {
    catch_unwind(AssertUnwindSafe(f)).ok().flatten().unwrap_or(-1)
}

fn stop(id: i64, mode: u8) -> i64 {
    ffi(|| {
        let registry = SESSIONS.lock().ok()?;
        let session = registry.1.get(&id)?;
        if session.ending.load(Relaxed) != 1 {
            session.ending.store(mode, Relaxed);
        }
        let _ = session.tx.try_send(None);
        Some(0)
    })
}
#[unsafe(no_mangle)]
extern "C" fn dmn_cancel(id: i64) -> i64 {
    stop(id, 1)
}
#[unsafe(no_mangle)]
extern "C" fn dmn_close(id: i64) -> i64 {
    stop(id, 2)
}
#[unsafe(no_mangle)]
extern "C" fn dmn_protocol_version() -> u32 {
    monty_proto::PROTOCOL_VERSION
}
