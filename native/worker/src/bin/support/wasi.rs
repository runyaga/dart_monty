//! Single-threaded WASI command loop over upstream's framed dispatcher.
use std::{
    collections::hash_map::RandomState,
    io::{self, Read, Write},
    panic,
    process::{ExitCode, exit},
    time::Instant,
};

use monty_proto::{
    MAX_FRAME_LEN,
    worker::{HandleOutcome, Worker, dispatch_frame, fatal_error_event},
    write_frame,
};
use monty_types::memory_limit_with_headroom;

#[path = "allocator.rs"]
mod allocator;

pub(super) fn run() -> ExitCode {
    let default_hook = panic::take_hook();
    panic::set_hook(Box::new(move |info| {
        let mut out = io::stdout();
        let _ = write_frame(&mut out, &fatal_error_event(&format!("child panicked: {info}")));
        let _ = out.flush();
        default_hook(info);
        exit(101);
    }));
    // Initialise WASI clock and randomness before the session arms its limit.
    let _ = Instant::now();
    let _ = RandomState::new();
    let mut child = Worker::default();
    let mut input = io::stdin().lock();
    let mut output = io::stdout();
    if let Err(error) = allocator::arm(None) {
        let _ = write_frame(&mut output, &fatal_error_event(error));
        let _ = output.flush();
        return ExitCode::from(4);
    }
    loop {
        let request = match read_frame(&mut input) {
            Ok(Some(frame)) => frame,
            Ok(None) => return ExitCode::SUCCESS,
            Err(error) => {
                let message = format!("malformed request frame: {error}");
                eprintln!("monty subprocess fatal error: {message}");
                let event = child.fatal_event(&message);
                if write_frame(&mut output, &event).is_err() || output.flush().is_err() {
                    return ExitCode::from(76);
                }
                return ExitCode::from(76);
            }
        };
        let (mut frames, mut outcome) = dispatch_frame(&mut child, &request);
        drop(request);
        let budget = child.session_budget();
        let limit = memory_limit_with_headroom(budget.max_memory, budget.type_check);
        if let Err(error) = allocator::arm(limit) {
            frames.clear();
            let _ = write_frame(&mut frames, &fatal_error_event(error));
            outcome = HandleOutcome::Shutdown;
        }
        if output.write_all(&frames).is_err() || output.flush().is_err() {
            return ExitCode::from(3);
        }
        match outcome {
            HandleOutcome::Continue => {}
            HandleOutcome::Shutdown => return ExitCode::SUCCESS,
            HandleOutcome::Fatal => return ExitCode::from(4),
        }
    }
}

fn read_frame(input: &mut impl Read) -> io::Result<Option<Vec<u8>>> {
    let mut prefix = [0; 4];
    loop {
        match input.read(&mut prefix[..1]) {
            Ok(0) => return Ok(None),
            Ok(_) => break,
            Err(error) if error.kind() == io::ErrorKind::Interrupted => {}
            Err(error) => return Err(error),
        }
    }
    input.read_exact(&mut prefix[1..])?;
    let len = u32::from_le_bytes(prefix);
    if len > MAX_FRAME_LEN {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            format!("frame of {len} bytes exceeds maximum of {MAX_FRAME_LEN} bytes"),
        ));
    }
    let mut frame = vec![0; 4 + len as usize];
    frame[..4].copy_from_slice(&prefix);
    input.read_exact(&mut frame[4..])?;
    Ok(Some(frame))
}

#[cfg(test)]
mod startup_tests {
    #[test]
    fn eof_still_sets_allocator_baseline() {
        use std::sync::atomic::Ordering::Relaxed;
        assert_eq!(monty_types::BASELINE_MEMORY.load(Relaxed), usize::MAX);
        assert_eq!(super::run(), std::process::ExitCode::SUCCESS);
        assert_ne!(monty_types::BASELINE_MEMORY.load(Relaxed), usize::MAX);
    }
}
