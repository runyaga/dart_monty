/// Self-relaunch: an AOT app (`dart build cli`) runs a copy of itself as its
/// worker process, so it ships no separate worker executable.
///
/// The parent relaunches its own executable with the flag
/// `--dart-monty-core-worker` as its only argument. In that child,
/// [runMontyWorkerIfChild] hands the
/// process to `dart_monty_worker_main` in the worker library, which serves
/// monty-proto on stdin and stdout until EOF or `Shutdown`, then exits with
/// its code.
///
/// The worker library is bundled only when the root package opts in, in its
/// pubspec:
///
/// ```yaml
/// hooks:
///   user_defines:
///     dart_monty:
///       build_worker: true
/// ```
library;

import 'package:dart_monty/src/transport/worker/self_relaunch_platform.dart';
import 'package:path/path.dart' as path;

part 'self_relaunch_status.dart';

/// Whether self-relaunch is armed in this isolate.
bool _armed = false;

/// The child exit status for a missing or unloadable bundled worker library.
// self_relaunch_test.dart asserts the worker-library exit status.
// ignore: unnecessarily-public-code
const int workerLibraryExitCode = 78;

/// The argument that marks a worker child process.
const String _workerFlag = '--dart-monty-core-worker';

/// The host operations of this platform.
final SelfRelaunchPlatform _platform = platformSelfRelaunch();

/// Diagnoses whether this executable can serve a self-relaunched worker.
///
/// An AOT executable finds its worker library in `../lib` beside itself.
/// Throws UnsupportedError on a platform without native worker support.
SelfRelaunchStatus diagnoseSelfRelaunch({
  void Function()? resolveWorker,
  String? executablePath,
  bool Function(String)? fileExists,
  String? operatingSystem,
}) {
  if (!_platform.supported) {
    throw UnsupportedError(
      'Self-relaunch requires a native worker platform.',
    );
  }
  if (!_armed) return const SelfRelaunchNotArmed();

  try {
    (resolveWorker ?? _platform.resolveWorker)();

    return const SelfRelaunchReady();
    // An unresolvable @Native symbol throws ArgumentError. It is a worker
    // library diagnosis, not an application failure.
  } catch (error) {
    if (error is! ArgumentError) rethrow;
    final host = operatingSystem ?? _platform.operatingSystem;
    final paths = _pathContext(host);
    final library = paths.normalize(
      paths.join(
        paths.dirname(executablePath ?? _platform.executablePath),
        '..',
        'lib',
        _workerLibraryName(host),
      ),
    );
    final exists = fileExists ?? _platform.fileExists;
    if (!exists(library)) return SelfRelaunchLibraryMissing(library);

    return SelfRelaunchLibraryUnloadable(library, '$error');
  }
}

/// Describes how to make a failed self-relaunch diagnosis usable.
String selfRelaunchRemedy(SelfRelaunchStatus status) => switch (status) {
  SelfRelaunchReady() => '',
  SelfRelaunchNotArmed() =>
    'runMontyWorkerIfChild(args) was not called as the first statement of '
        'main: call runMontyWorkerIfChild(args) as the first statement of '
        'main. Or set workerLocation to the path of a worker executable.',
  SelfRelaunchLibraryMissing(:final path) =>
    "the worker library $path is missing from the bundle: ship the bundle's "
        'lib/ directory next to bin/ unchanged, or rebuild with dart build '
        'cli. If the bundle has no lib/ directory, enable the root pubspec '
        'opt-in (hooks: user_defines: dart_monty: build_worker: true). '
        'Or set workerLocation to the path of a worker executable.',
  SelfRelaunchLibraryUnloadable(:final path, :final error) =>
    'the worker library $path exists but cannot be loaded: $error: rebuild '
        'it for this platform (dart build cli) or replace the file. Or set '
        'workerLocation to the path of a worker executable.',
};

/// Formats the one-line diagnostic written by a failed worker child.
String _selfRelaunchWorkerDiagnostic(SelfRelaunchStatus status) =>
    'dart_monty worker: dart_monty_worker_main: '
            '${selfRelaunchRemedy(status)}'
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

/// Returns the worker child's one-line failure diagnostic, if it has one.
// self_relaunch_test.dart checks the child failure line for every status.
// ignore: unnecessarily-public-code
String? workerChildFailureLine(SelfRelaunchStatus status) => switch (status) {
  SelfRelaunchLibraryMissing() ||
  SelfRelaunchLibraryUnloadable() => _selfRelaunchWorkerDiagnostic(status),
  SelfRelaunchReady() || SelfRelaunchNotArmed() => null,
};

/// Serves a worker child or arms self-relaunch in the current isolate.
/// On a platform without native worker support, such as the browser, it
/// returns without arming.
///
/// The parent uses `--dart-monty-core-worker` as the child's only argument.
/// Such a child serves the binary protocol on standard input and output until
/// EOF or Shutdown, then exits with the worker status. A missing or unloadable
/// worker library writes one diagnostic line to standard error and exits with
/// status 78.
///
/// Call this as the first statement of `main`, before any output, because a
/// child reserves standard output for the protocol. The armed state is
/// isolate-local.
/// Every secondary isolate that locates a worker, including one entered by
/// `Isolate.run`, must call this before it starts a pool.
void runMontyWorkerIfChild(List<String> args) {
  if (!_platform.supported) return;
  _runMontyWorkerIfChild(
    args,
    exitProcess: _platform.exitProcess,
    writeStderr: _platform.writeStderr,
    resolveWorker: _platform.resolveWorker,
    diagnose: diagnoseSelfRelaunch,
    workerMain: _platform.workerMain,
  );
}

/// Runs the child handoff with host operations supplied by a test.
// self_relaunch_availability_test.dart:_runResolvableChild calls it.
// ignore: unnecessarily-public-code, unused-code
void runMontyWorkerIfChildWithSeams(
  List<String> args, {
  required void Function(int) exitProcess,
  required void Function(String) writeStderr,
  required void Function() resolveWorker,
  required SelfRelaunchStatus Function({
    void Function()? resolveWorker,
  })
  diagnose,
  required int Function() workerMain,
}) => _runMontyWorkerIfChild(
  args,
  exitProcess: exitProcess,
  writeStderr: writeStderr,
  resolveWorker: resolveWorker,
  diagnose: diagnose,
  workerMain: workerMain,
);

void _runMontyWorkerIfChild(
  List<String> args, {
  required void Function(int) exitProcess,
  required void Function(String) writeStderr,
  required void Function() resolveWorker,
  required SelfRelaunchStatus Function({
    void Function()? resolveWorker,
  })
  diagnose,
  required int Function() workerMain,
}) {
  _armed = true;
  if (args case [_workerFlag]) {
    final status = diagnose(resolveWorker: resolveWorker);
    final failureLine = workerChildFailureLine(status);
    if (failureLine != null) {
      writeStderr(failureLine);
      exitProcess(workerLibraryExitCode);

      return;
    }
    exitProcess(workerMain());
  }
}

/// Whether this process can relaunch itself as a worker: it called
/// [runMontyWorkerIfChild], and the worker library is bundled with it.
///
/// Resolving the library loads it into this process. Its entry point is not
/// called.
/// [resolveWorker] replaces symbol resolution in tests, where other isolates
/// may already have loaded the library into the process.
bool selfRelaunchAvailable({
  void Function()? resolveWorker,
}) =>
    _platform.supported &&
    diagnoseSelfRelaunch(resolveWorker: resolveWorker) is SelfRelaunchReady;

String _workerLibraryName(String operatingSystem) => switch (operatingSystem) {
  'windows' => 'dart_monty_worker.dll',
  'macos' => 'libdart_monty_worker.dylib',
  _ => 'libdart_monty_worker.so',
};

path.Context _pathContext(String operatingSystem) => path.Context(
  style: operatingSystem == 'windows' ? path.Style.windows : path.Style.posix,
);
