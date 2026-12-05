//! wasm32-wasip1 turn exports: one framed request in, that turn's framed events
//! out, through pinned upstream `monty_proto::worker::dispatch_frame`. Mirrors
//! the turn loop of `crates/monty-wasm-runtime/src/lib.rs`: warm the clock and
//! RNG before the first session, re-arm the allocator after every turn, and
//! answer a refused arm with one `FatalError` and Shutdown. Print events arrive
//! buffered in the reply.
use std::{
    cell::{Cell, RefCell},
    collections::hash_map::RandomState,
    mem,
    time::Instant,
};

use monty_proto::{
    worker::{HandleOutcome, Worker, dispatch_frame, fatal_error_event},
    write_frame,
};
use monty_types::memory_limit_with_headroom;

thread_local! {
    static MEMORY_BUDGET: Cell<u64> = const { Cell::new(0) };
    static CHILD: RefCell<Box<Worker>> = RefCell::new(new_child());
    static OUT: RefCell<Vec<u8>> = const { RefCell::new(Vec::new()) };
    static OUTCOME: RefCell<u32> = const { RefCell::new(0) };
}

/// Compatibility no-op retained so the checked symbol inventory stays exact.
/// Print backpressure left with streaming prints: dispatch returns one buffered
/// batch, so there is nothing to pace.
#[unsafe(no_mangle)]
pub extern "C" fn dmw_set_backpressure(enabled: u32) {
    let _ = enabled;
}

/// Returns the cached effective budget with presence and type-check flags.
#[unsafe(no_mangle)]
pub extern "C" fn dmw_memory_budget() -> u64 {
    MEMORY_BUDGET.with(Cell::get)
}

fn new_child() -> Box<Worker> {
    // First use of the WASI clock and random source, before any limit applies.
    let _ = Instant::now();
    let _ = RandomState::new();
    // Keep the worker allocation in the baseline before any request buffer.
    let child = Box::new(Worker::default());
    monty_alloc::set_hard_limit(None).expect("worker allocator is installed");
    child
}

/// Allocates `len` bytes for the host to write a request frame into.
#[unsafe(no_mangle)]
pub extern "C" fn dmw_alloc(len: usize) -> *mut u8 {
    // Establish the baseline before allocating the host request buffer.
    CHILD.with(|_| {});
    let mut buf = vec![0u8; len.max(1)];
    let ptr = buf.as_mut_ptr();
    mem::forget(buf);
    ptr
}

/// Frees a buffer from [`dmw_alloc`].
///
/// # Safety
/// `ptr` and `len` must come from one `dmw_alloc` call, freed once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dmw_free(ptr: *mut u8, len: usize) {
    // SAFETY: the caller passes back the pointer and length of a `dmw_alloc`
    // allocation, whose capacity is exactly `len.max(1)`.
    drop(unsafe { Vec::from_raw_parts(ptr, len.max(1), len.max(1)) });
}

/// Length of the reply returned by the last [`dmw_dispatch`].
#[unsafe(no_mangle)]
pub extern "C" fn dmw_out_len() -> usize {
    OUT.with_borrow(Vec::len)
}

/// Outcome of the last [`dmw_dispatch`]: 0 = Continue, 1 = Shutdown, 2 = Fatal.
#[unsafe(no_mangle)]
pub extern "C" fn dmw_last_outcome() -> u32 {
    OUTCOME.with_borrow(|outcome| *outcome)
}

/// Protocol version this module speaks; the host refuses a mismatch before
/// `Configure`.
#[unsafe(no_mangle)]
pub extern "C" fn dmw_protocol_version() -> u32 {
    monty_proto::PROTOCOL_VERSION
}

/// One turn. Returns a pointer to `dmw_out_len()` bytes of framed events, valid
/// until the next call.
///
/// # Safety
/// A nonempty buffer must come from dmw_alloc and is consumed exactly once.
/// Null or zero length denotes a non-owning empty probe.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn dmw_dispatch(ptr: *const u8, len: usize) -> *const u8 {
    // Free the previous reply before the turn runs: the allocator charges every
    // live allocation to the session's memory budget, and the host has already
    // copied it. `take`, not `clear`, so the capacity goes too.
    drop(OUT.with_borrow_mut(mem::take));
    let request = if ptr.is_null() || len == 0 {
        Vec::new()
    } else {
        // SAFETY: the host transfers the allocation returned by dmw_alloc,
        // whose capacity is `len.max(1)`; `len` bytes are initialised.
        unsafe { Vec::from_raw_parts(ptr.cast_mut(), len, len.max(1)) }
    };
    let (mut frames, outcome, armed) = CHILD.with_borrow_mut(|child| {
        let (frames, outcome) = dispatch_frame(child, &request);
        // Upstream borrows the request while the turn runs, so the host's
        // allocation is released here, after dispatch returns.
        drop(request);
        let budget = child.session_budget();
        MEMORY_BUDGET.set(
            budget.max_memory.map_or(0, |value| (1_u64 << 32) | value as u64) | (u64::from(budget.type_check) << 33),
        );
        let limit = memory_limit_with_headroom(budget.max_memory, budget.type_check);
        (frames, outcome, monty_alloc::set_hard_limit(limit))
    });
    // As monty-wasm-runtime: a refused arm replaces the turn's events with one
    // FatalError.
    let outcome = match armed {
        Ok(()) => outcome,
        Err(error) => {
            frames.clear();
            let _ = write_frame(&mut frames, &fatal_error_event(error));
            HandleOutcome::Shutdown
        }
    };
    OUTCOME.with_borrow_mut(|code| {
        *code = match outcome {
            HandleOutcome::Continue => 0,
            HandleOutcome::Shutdown => 1,
            HandleOutcome::Fatal => 2,
        }
    });
    OUT.with_borrow_mut(|out| {
        *out = frames;
        out.as_ptr()
    })
}

#[cfg(test)]
mod startup_tests {
    #[test]
    fn request_allocation_sets_allocator_baseline() {
        use std::sync::atomic::Ordering::Relaxed;
        assert_eq!(monty_types::BASELINE_MEMORY.load(Relaxed), usize::MAX);
        let ptr = super::dmw_alloc(1024 * 1024);
        let baseline = monty_types::BASELINE_MEMORY.load(Relaxed);
        assert_ne!(baseline, usize::MAX);
        assert!(monty_types::LIVE_MEMORY.load(Relaxed) >= baseline + 1024 * 1024);
        // SAFETY: the request buffer comes from dmw_alloc and is freed once.
        unsafe { super::dmw_free(ptr, 1024 * 1024) };
    }
}
