use std::{
    ffi::{CStr, c_char, c_void},
    mem::transmute,
    ptr::fn_addr_eq,
    sync::OnceLock,
};
#[repr(C)]
struct ApiEntry {
    name: *const c_char,
    function: *const c_void,
}
#[repr(C)]
struct Api {
    major: i32,
    minor: i32,
    functions: *const ApiEntry,
}
#[repr(C)]
#[derive(Clone, Copy)]
struct Typed {
    kind: i32,
    length: isize,
    values: *const u8,
}
#[repr(C)]
union Value {
    integer: i64,
    typed: Typed,
    storage: [usize; 5],
}
#[repr(C)]
struct Object {
    kind: i32,
    value: Value,
}
type Post = unsafe extern "C" fn(i64, *mut Object) -> bool;
static POST: OnceLock<Post> = OnceLock::new();
/// # Safety
/// The caller supplies a live SDK API DL table with terminated entries and a permanent post function.
pub unsafe fn init(data: *const c_void, on_init: impl FnOnce()) -> i64 {
    if data.is_null() {
        return -1;
    }
    // SAFETY: the caller supplies a live SDK API DL table and terminated entries.
    unsafe {
        let api = &*data.cast::<Api>();
        if api.major != 2 || api.functions.is_null() {
            return -1;
        }
        let mut entry = api.functions;
        while !(*entry).name.is_null() {
            if CStr::from_ptr((*entry).name) == c"Dart_PostCObject" && !(*entry).function.is_null() {
                let post: Post = transmute((*entry).function);
                let installed = POST.get_or_init(|| {
                    on_init();
                    post
                });
                return if fn_addr_eq(*installed, post) { 0 } else { -1 };
            }
            entry = entry.add(1);
        }
    }
    -1
}
pub fn post(port: i64, integer: i64, bytes: Option<&[u8]>) -> bool {
    let Ok(length) = isize::try_from(bytes.map_or(0, <[u8]>::len)) else {
        return false;
    };
    let typed = bytes.map(|bytes| Typed {
        kind: 2,
        length,
        values: bytes.as_ptr(),
    });
    let mut object = Object {
        kind: if typed.is_some() { 7 } else { 3 },
        value: typed.map_or(Value { integer }, |typed| Value { typed }),
    };
    // SAFETY: regular typed data and scalars are copied synchronously by the VM.
    unsafe { POST.get().is_some_and(|post| post(port, &raw mut object)) }
}
pub fn is_initialized() -> bool {
    POST.get().is_some()
}
