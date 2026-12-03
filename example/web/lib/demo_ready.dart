/// Shared boot signals for the browser demo gate.
///
/// Entrypoints call [montyDemoReady] after boot or [montyDemoFailed] on a
/// caught boot failure. An uncaught error bypasses both signals. The gate
/// waits for `window.__montyDemoReady` and fails on
/// `window.__montyDemoError`. A compilation alone cannot establish that the
/// page loads its assets or starts its worker.
library;

import 'dart:js_interop';

@JS('window.__montyDemoReady')
external set _readySignal(JSString value);

@JS('window.__montyDemoError')
external set _errorSignal(JSString value);

/// Announces that the demo named [demo] has finished booting.
///
/// This setter performs no health check. The caller defines the milestone.
/// Home awaits a warmup feed. Agent and Sandbox expose their APIs after pool
/// startup. Ladder finishes its processing loop, including reported failures
/// and skips. Never call it merely at the top of `main()`.
///
/// The gate in `tool/check_demo_pages.sh` consumes the signal.
void montyDemoReady(String demo) {
  _readySignal = demo.toJS;
}

/// Announces that the demo named [demo] could not boot, because of [reason].
///
/// This lets the gate report the cause without waiting for its readiness
/// timeout.
void montyDemoFailed(String demo, String reason) {
  _errorSignal = '$demo: $reason'.toJS;
}
