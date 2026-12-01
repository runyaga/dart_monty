/// The self-relaunch host operations, selected per platform.
library;

export 'self_relaunch_stub.dart'
    if (dart.library.ffi) 'self_relaunch_ffi.dart'
    show platformSelfRelaunch;

/// The host operations that self-relaunch needs.
abstract interface class SelfRelaunchPlatform {
  /// Whether this platform can serve a self-relaunched worker.
  bool get supported;

  /// The host operating system name.
  String get operatingSystem;

  /// The path of the running executable.
  String get executablePath;

  /// Whether [path] exists on the host.
  bool fileExists(String path);

  /// Resolves the worker library entry point.
  void resolveWorker();

  /// Runs the worker loop and returns its exit code.
  int workerMain();

  /// Ends the process with [code].
  void exitProcess(int code);

  /// Writes [line] to standard error.
  void writeStderr(String line);
}
