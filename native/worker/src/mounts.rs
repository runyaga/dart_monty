//! Host-side monty-fs bridge. No interpreter runs here.
//! Mount allocations bypass the in-process interpreter's memory accounting and stay within the mount service memory limit.
//!
//! ABI ownership: input pointers are borrowed for one synchronous call. Output
//! buffers belong to Rust until dmfs_free(pointer, length). Handles are positive
//! process-global IDs; zero and negative values are never handles. Errors are
//! thread-local and remain valid until the next failing call on that thread.
//!
//! Retained responsibilities and their authority (monty 1.3.0 crates):
//! - directory capabilities: monty-fs src/mount_table.rs MountRoot::{open,virtual_path,host_path} plus derived Clone
//! - configuration holder and fresh feed construction: monty-fs src/mount_table.rs Mount::{with_root,root,virtual_path,host_path,mode,write_bytes_limit,memory_usage_limit,with_memory_usage_limit}
//! - access-mode parsing and fresh overlay state: monty-fs src/mount_mode.rs MountMode::{from_mode_str,as_str}
//! - overlap checks, write and memory limits, dispatch: monty-fs src/mount_table.rs MountTable::{new,push_mount,handle_os_call} and MountCallOutcome
//! - Python mount exceptions: monty-fs src/error.rs MountError::into_exception; monty-types src/exceptions.rs MontyException::message
//! - OS-call decode and resume encode: monty-proto src/frame.rs decode_frame, src/convert/os_call.rs os_call_from_proto, src/convert/resume.rs ext_result_to_proto, prost Message::encode_to_vec
//! - allocator constraints, with in-process isolation evidence owned by issue 94: monty-alloc src/lib.rs LimitedAllocator, set_hard_limit; monty-types src/resource.rs LIVE_MEMORY, BASELINE_MEMORY
//! - handle IDs, borrowed strings, locking, panic containment, thread-local errors, output buffers and finalizers: local ABI contract in this file, no upstream C ABI replaces it

use std::{
    cell::RefCell,
    collections::HashMap,
    ffi::c_void,
    mem,
    panic::{AssertUnwindSafe, catch_unwind},
    ptr, slice, str,
    sync::{LazyLock, Mutex},
};

use crate::allocator::MountScope;
use monty_fs::{Mount, MountCallOutcome, MountError, MountMode, MountRoot, MountTable};
use monty_proto::{decode_frame, ext_result_to_proto, os_call_from_proto, pb};
use monty_types::ExtFunctionResult;
use prost::Message;

/// A root's configuration, held as the upstream mount it describes. The
/// template is never dispatched: every feed builds its own mount from it.
struct RootEntry {
    mount: Option<Mount>,
    virtual_path: String,
}

#[derive(Default)]
struct State {
    next: i64,
    roots: HashMap<i64, RootEntry>,
    tables: HashMap<i64, MountTable>,
}

impl State {
    fn id(&mut self) -> Result<i64, String> {
        self.next = self.next.checked_add(1).ok_or("mount handle space exhausted")?;
        Ok(self.next)
    }
}

static STATE: LazyLock<Mutex<State>> = LazyLock::new(|| Mutex::new(State::default()));
/// Borrowed UTF-8, including embedded NULs. Valid until the call returns (or,
/// for last_error, until the next failed call on the same thread).
#[repr(C)]
#[derive(Default)]
pub(crate) struct MountString {
    pub(crate) data: *const u8,
    pub(crate) len: usize,
}

#[derive(Default)]
struct ErrorMessage {
    bytes: Vec<u8>,
    view: MountString,
}

thread_local! {
    static ERROR: RefCell<ErrorMessage> = RefCell::new(ErrorMessage::default());
}

fn attempt(f: impl FnOnce() -> Result<i64, String>) -> i64 {
    let _scope = MountScope::enter();
    match catch_unwind(AssertUnwindSafe(f)) {
        Ok(Ok(value)) => value,
        outcome => {
            let message = match outcome {
                Ok(Err(message)) => message,
                _ => "native mount service panicked".to_owned(),
            };
            ERROR.with(|error| {
                error.borrow_mut().bytes = message.into_bytes();
            });
            -1
        }
    }
}

fn mount_error(error: MountError) -> String {
    // The Python binding exposes the exception message, not MountError's
    // diagnostic Display (which adds "invalid mount:" / "overlapping mounts:").
    error.into_exception().message().unwrap_or_default().to_owned()
}

unsafe fn text<'a>(ptr: *const MountString) -> Result<&'a str, String> {
    if ptr.is_null() {
        return Err("null mount string".to_owned());
    }
    // SAFETY: the ABI caller supplies a live string descriptor and len readable
    // bytes. Empty strings may carry null data, which is never dereferenced.
    let view = unsafe { &*ptr };
    let bytes = if view.len == 0 {
        &[]
    } else {
        if view.data.is_null() {
            return Err("null mount string data".to_owned());
        }
        // SAFETY: the caller owns this borrowed buffer until return.
        unsafe { slice::from_raw_parts(view.data, view.len) }
    };
    str::from_utf8(bytes).map_err(|e| e.to_string())
}

unsafe fn output(bytes: Vec<u8>, ptr: *mut *mut u8, len: *mut usize) -> Result<i64, String> {
    if ptr.is_null() || len.is_null() {
        return Err("null mount output".to_owned());
    }
    let mut bytes = bytes.into_boxed_slice();
    // SAFETY: the caller supplies writable output slots; the boxed slice is
    // leaked to the caller and reclaimed only by dmfs_free with this length.
    unsafe {
        *len = bytes.len();
        *ptr = bytes.as_mut_ptr();
    }
    mem::forget(bytes);
    Ok(1)
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn dmfs_open(
    virtual_path: *const MountString,
    host: *const MountString,
    mode: *const MountString,
    write_limit: i64,
    memory_limit: u64,
) -> i64 {
    attempt(|| {
        // SAFETY: all three strings are borrowed from the synchronous ABI caller.
        let (virtual_path, host, mode) = unsafe { (text(virtual_path)?, text(host)?, text(mode)?) };
        let access = MountMode::from_mode_str(mode)?;
        let root = MountRoot::open(virtual_path, host).map_err(mount_error)?;
        // A negative write limit means unlimited; zero is a real zero-byte budget.
        let write_bytes_limit = u64::try_from(write_limit).ok();
        let mount = Mount::with_root(root, access, write_bytes_limit).with_memory_usage_limit(memory_limit);
        let mut state = STATE.lock().map_err(|e| e.to_string())?;
        let id = state.id()?;
        state.roots.insert(
            id,
            RootEntry {
                virtual_path: mount.virtual_path().to_owned(),
                mount: Some(mount),
            },
        );
        Ok(id)
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn dmfs_root_info(id: i64, ptr: *mut *mut u8, len: *mut usize) -> i64 {
    attempt(|| {
        let state = STATE.lock().map_err(|e| e.to_string())?;
        let entry = state.roots.get(&id).ok_or("unknown mount root")?;
        let mount = entry
            .mount
            .as_ref()
            .ok_or_else(|| format!("mount '{}' is closed", entry.virtual_path))?;
        let mut bytes = mount.host_path().to_string_lossy().as_bytes().to_vec();
        bytes.push(0);
        bytes.extend_from_slice(mount.virtual_path().as_bytes());
        // SAFETY: output slots are supplied by the caller.
        unsafe { output(bytes, ptr, len) }
    })
}

#[unsafe(no_mangle)]
pub(crate) extern "C" fn dmfs_close(id: i64) {
    let _scope = MountScope::enter();
    if let Ok(mut state) = STATE.lock()
        && let Some(entry) = state.roots.get_mut(&id)
    {
        entry.mount = None;
    }
}

// NativeFinalizer's ABI takes a void pointer, not an integer. The pointer is
// only an opaque encoding of the handle, and is never dereferenced.
#[unsafe(no_mangle)]
pub(crate) extern "C" fn dmfs_finalize(token: *mut c_void) {
    let _scope = MountScope::enter();
    if let Ok(id) = i64::try_from(token as usize)
        && let Ok(mut state) = STATE.lock()
    {
        // Roots and tables share one monotonically increasing ID space.
        // Release an abandoned root (including its closed label) or table.
        // Explicit table close detaches its finalizer; repeated release is safe.
        state.roots.remove(&id);
        state.tables.remove(&id);
    }
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn dmfs_begin_feed(ids: *const i64, count: usize) -> i64 {
    attempt(|| {
        let ids = if count == 0 {
            &[]
        } else {
            if ids.is_null() {
                return Err("null mount handles".to_owned());
            }
            // SAFETY: caller supplies count live i64 handles.
            unsafe { slice::from_raw_parts(ids, count) }
        };
        let mut state = STATE.lock().map_err(|e| e.to_string())?;
        let mut table = MountTable::new();
        for id in ids {
            let root = state.roots.get(id).ok_or("mount root is closed")?;
            let Some(template) = root.mount.as_ref() else {
                return Err(format!("mount '{}' is closed", root.virtual_path));
            };
            // Every feed owns a fresh mount: its own overlay state, write
            // counter and memory budget, over the shared root descriptor.
            let mode = MountMode::from_mode_str(template.mode().as_str())?;
            let descriptor = template.root().clone();
            let mount = Mount::with_root(descriptor, mode, template.write_bytes_limit())
                .with_memory_usage_limit(template.memory_usage_limit());
            table.push_mount(mount).map_err(mount_error)?;
        }
        let id = state.id()?;
        state.tables.insert(id, table);
        Ok(id)
    })
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn dmfs_call(
    id: i64,
    bytes: *const u8,
    size: usize,
    ptr: *mut *mut u8,
    len: *mut usize,
) -> i64 {
    attempt(|| {
        if bytes.is_null() {
            return Err("null OS call".to_owned());
        }
        // SAFETY: caller supplies size readable bytes, live until return.
        let bytes = unsafe { slice::from_raw_parts(bytes, size) };
        let call = decode_frame::<pb::OsCall>(bytes).map_err(|e| e.to_string())?;
        let (call_id, call) = os_call_from_proto(call).map_err(|e| e.to_string())?;
        let mut state = STATE.lock().map_err(|e| e.to_string())?;
        let table = state.tables.get_mut(&id).ok_or("mount table is closed")?;
        let result = match table.handle_os_call(call) {
            MountCallOutcome::NotHandled(_) => return Ok(0),
            MountCallOutcome::Handled(Ok(value)) => ExtFunctionResult::Return(value),
            MountCallOutcome::Handled(Err(error)) => ExtFunctionResult::Error(error.into_exception()),
        };
        let (result, values) = ext_result_to_proto(result);
        let reply = pb::ResumeCall {
            call_id,
            result: Some(result),
            values,
        };
        // SAFETY: caller supplies writable output slots.
        unsafe { output(reply.encode_to_vec(), ptr, len) }
    })
}

#[unsafe(no_mangle)]
pub(crate) extern "C" fn dmfs_end_feed(id: i64) {
    let _scope = MountScope::enter();
    if let Ok(mut state) = STATE.lock() {
        state.tables.remove(&id);
    }
}

#[unsafe(no_mangle)]
pub(crate) unsafe extern "C" fn dmfs_free(ptr: *mut u8, len: usize) {
    let _scope = MountScope::enter();
    if !ptr.is_null() {
        // SAFETY: caller returns exactly the allocation and length from output,
        // once only, after it has stopped accessing the buffer.
        unsafe { drop(Box::from_raw(ptr::slice_from_raw_parts_mut(ptr, len))) };
    }
}

#[unsafe(no_mangle)]
pub(crate) extern "C" fn dmfs_last_error() -> *const MountString {
    let _scope = MountScope::enter();
    ERROR.with(|error| {
        let mut error = error.borrow_mut();
        error.view = MountString {
            data: error.bytes.as_ptr(),
            len: error.bytes.len(),
        };
        ptr::from_ref(&error.view)
    })
}
