/// Reports the completed installation.
final class WorkerInstallResult {
  /// Creates an installation report.
  const WorkerInstallResult({
    required this.path,
    required this.alreadyInstalled,
    required this.downloaded,
  });

  /// Installed cache-file path.
  // hook/build.dart reports the installed path of a worker.
  // ignore: unnecessarily-public-code
  final String path;

  /// Whether a valid existing cache file satisfied the request.
  // hook/build.dart reports whether the cache entry was already present.
  // ignore: unnecessarily-public-code
  final bool alreadyInstalled;

  /// Whether this request downloaded an archive.
  // worker_install_test.dart asserts whether the request downloaded an archive.
  // ignore: unnecessarily-public-code
  final bool downloaded;
}
