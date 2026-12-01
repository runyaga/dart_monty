/// Shared boot signals for the browser demo gate.
///
/// Every entrypoint calls [montyDemoReady] after boot or [montyDemoFailed] on
/// failure. The gate waits for `window.__montyDemoReady` and fails on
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
/// Call this at the point where the demo is genuinely usable — after the WASM
/// bridge has initialised, or after an auto-running demo has completed its
/// workload — never merely at the top of `main()`. The whole value of the
/// signal is that reaching it required the demo to actually work.
void montyDemoReady(String demo) {
  _readySignal = demo.toJS;
}

/// Announces that the demo named [demo] could not boot, because of [reason].
///
/// This exists so a broken demo fails the gate in a second with a stated cause
/// rather than in two minutes with "timed out waiting for a ready signal".
void montyDemoFailed(String demo, String reason) {
  _errorSignal = '$demo: $reason'.toJS;
}
