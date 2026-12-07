/// The transport selected for every interpreter in a pool.
enum MontyBackend {
  /// Process on native platforms, in-process FFI on iOS and browser worker
  /// on the web.
  platformDefault,

  /// A separate native process.
  process,

  /// A browser Web Worker.
  browser,

  /// A native thread with cooperative memory and duration limits.
  ffi,

  /// In-process FFI wasm sandbox: preemptive cancellation, hard memory ceiling.
  ffiWasm,
}

/// The isolation provided by the selected transport.
///
/// Pool reporting resolves [MontyBackend.platformDefault] to [process] on
/// native platforms, [none] on iOS and [webWorker] in browsers. Explicit
/// [MontyBackend.ffi] selects [none]. Isolation describes the interpreter's
/// fault boundary, not a boundary around Dart host callbacks.
enum Isolation {
  /// A separate operating system process.
  process,

  /// A browser Web Worker.
  webWorker,

  /// In-process execution without transport isolation.
  ///
  /// Checkouts require a feed or turn duration limit. Memory checks are
  /// soft only, and a native abort can end the host application.
  none,

  /// In-process guest linear memory isolation without process isolation.
  wasm,
}

/// Refuses an unsupported backend selection.
final class MontyBackendException implements Exception {
  /// The selected backend and the reason for refusal.
  const MontyBackendException(this.backend, this.message);

  /// The requested transport.
  final MontyBackend backend;

  /// The reason for refusal.
  final String message;

  @override
  String toString() => 'MontyBackendException(${backend.name}): $message';
}
