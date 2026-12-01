//! The worker executable. Arguments are ignored: configuration arrives in the
//! protocol's `Configure` request.
use std::process::ExitCode;

// The wasm32 bin installs its own allocator (exit 65 on OOM) and must not link
// the library, which declares the reactor's allocator.
#[cfg(target_arch = "wasm32")]
#[path = "support/wasi.rs"]
mod wasi;

fn main() -> ExitCode {
    #[cfg(target_arch = "wasm32")]
    return wasi::run();
    #[cfg(not(target_arch = "wasm32"))]
    dart_monty_worker::run_stdio()
}
