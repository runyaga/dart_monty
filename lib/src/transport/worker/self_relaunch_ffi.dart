/// The self-relaunch host operations on a native worker platform.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:dart_monty/src/transport/worker/self_relaunch_platform.dart';

/// The self-relaunch host operations backed by the worker library.
SelfRelaunchPlatform platformSelfRelaunch() => const _SelfRelaunchFfi();

/// The worker loop in the bundled worker library. The build hook emits it as
/// the code asset for the worker library's URI. Runs on the calling thread,
/// which it blocks until the worker ends. It starts one thread of its own and
/// never spawns a process.
@Native<Int32 Function()>(
  symbol: 'dart_monty_worker_main',
  assetId: 'package:dart_monty/src/transport/worker/self_relaunch.dart',
)
external int _workerMain();

/// The self-relaunch host operations backed by the worker library.
final class _SelfRelaunchFfi implements SelfRelaunchPlatform {
  /// Creates the operations without resolving a native symbol.
  const _SelfRelaunchFfi();

  @override
  bool get supported => true;

  @override
  String get operatingSystem => Platform.operatingSystem;

  @override
  String get executablePath => Platform.resolvedExecutable;

  @override
  bool fileExists(String path) => File(path).existsSync();

  @override
  void resolveWorker() {
    Native.addressOf<NativeFunction<Int32 Function()>>(_workerMain);
  }

  @override
  int workerMain() => _workerMain();

  @override
  void exitProcess(int code) => exit(code);

  @override
  void writeStderr(String line) => stderr.writeln(line);
}
