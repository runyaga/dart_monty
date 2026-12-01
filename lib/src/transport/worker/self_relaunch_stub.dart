/// The self-relaunch host operations where `dart:ffi` is unavailable.
library;

import 'package:dart_monty/src/transport/worker/self_relaunch_platform.dart';

export 'self_relaunch.dart' show runMontyWorkerIfChild;

/// The self-relaunch host operations that refuse every host operation.
SelfRelaunchPlatform platformSelfRelaunch() => const _SelfRelaunchStub();

/// The self-relaunch host operations that refuse every host operation.
final class _SelfRelaunchStub implements SelfRelaunchPlatform {
  /// Creates the operations without touching the host.
  const _SelfRelaunchStub();

  @override
  bool get supported => false;

  @override
  String get operatingSystem => _unsupported();

  @override
  String get executablePath => _unsupported();

  @override
  bool fileExists(String path) => _unsupported();

  @override
  void resolveWorker() => _unsupported();

  @override
  int workerMain() => _unsupported();

  @override
  void exitProcess(int code) => _unsupported();

  @override
  void writeStderr(String line) => _unsupported();

  /// Refuses the operation: this platform has no native worker library.
  Never _unsupported() => throw UnsupportedError(
    'Self-relaunch requires a native worker platform.',
  );
}
