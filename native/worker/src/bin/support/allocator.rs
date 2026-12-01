//! Command allocator uses upstream accounting and exits with the OOM status.
#![expect(unsafe_code, reason = "GlobalAlloc forwards valid layouts and pointers to System")]
use monty_types::{BASELINE_MEMORY, LIVE_MEMORY, OOM_EXIT_CODE};
use std::{
    alloc::{GlobalAlloc, Layout, System},
    fmt,
    io::{self, Write},
    process::exit,
    sync::atomic::{AtomicBool, AtomicUsize, Ordering::Relaxed},
};

static LIMIT: AtomicUsize = AtomicUsize::new(usize::MAX);
#[global_allocator]
static ALLOC: CommandAllocator = CommandAllocator;
struct CommandAllocator;

pub(super) fn arm(budget: Option<usize>) -> Result<(), &'static str> {
    let live = LIVE_MEMORY.load(Relaxed);
    if live == 0 {
        return Err("command allocator is not installed");
    }
    let baseline = BASELINE_MEMORY.fetch_min(live, Relaxed).min(live);
    LIMIT.store(
        budget.map_or(usize::MAX, |bytes| baseline.saturating_add(bytes)),
        Relaxed,
    );
    Ok(())
}

fn charge(size: usize) {
    if LIVE_MEMORY.fetch_add(size, Relaxed).saturating_add(size) > LIMIT.load(Relaxed) {
        out_of_memory(format_args!(
            "monty worker: allocation of {size} bytes exceeds the memory limit"
        ));
    }
}
fn checked(ptr: *mut u8, size: usize) -> *mut u8 {
    if ptr.is_null() {
        out_of_memory(format_args!("monty worker: allocation of {size} bytes failed"));
    }
    ptr
}

#[cold]
#[inline(never)]
fn out_of_memory(reason: fmt::Arguments<'_>) -> ! {
    static REPORTING: AtomicBool = AtomicBool::new(false);
    // Stderr can allocate, so lift the limit before reporting the failure.
    LIMIT.store(usize::MAX, Relaxed);
    if !REPORTING.swap(true, Relaxed) {
        let _ = writeln!(io::stderr(), "{reason}");
    }
    exit(OOM_EXIT_CODE);
}

// SAFETY: layouts and pointers pass unchanged to System, with shared upstream accounting.
unsafe impl GlobalAlloc for CommandAllocator {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        charge(layout.size());
        // SAFETY: the caller supplies a valid allocation layout.
        checked(unsafe { System.alloc(layout) }, layout.size())
    }
    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        charge(layout.size());
        // SAFETY: the caller supplies a valid allocation layout.
        checked(unsafe { System.alloc_zeroed(layout) }, layout.size())
    }
    unsafe fn dealloc(&self, ptr: *mut u8, layout: Layout) {
        LIVE_MEMORY.fetch_sub(layout.size(), Relaxed);
        // SAFETY: this pointer and layout belong to an allocation from System.
        unsafe { System.dealloc(ptr, layout) };
    }
    unsafe fn realloc(&self, ptr: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        if size >= layout.size() {
            charge(size - layout.size());
        } else {
            LIVE_MEMORY.fetch_sub(layout.size() - size, Relaxed);
        }
        // SAFETY: this live System allocation and new size satisfy GlobalAlloc's contract.
        checked(unsafe { System.realloc(ptr, layout, size) }, size)
    }
}
