// Installs both native release artifacts into an isolated cache.
import 'dart:io';

import 'package:dart_monty/src/transport/worker/worker_install.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.length != 4) {
    throw ArgumentError('expected manifest, platform, cache and mirror');
  }
  final manifest = WorkerManifest.fromJson(
    File(arguments[0]).readAsStringSync(),
  );
  final target = manifest.targetFor(arguments[1]);
  final worker = target?.worker;
  final library = target?.library;
  if (worker == null || library == null) {
    throw StateError('release requires worker and library artifacts');
  }
  for (final artifact in [worker, library]) {
    final archive = artifact.archive;
    if (archive == null) throw StateError('release archive required');
    final url = arguments[3]
        .replaceAll('{version}', manifest.version ?? '')
        .replaceAll('{archive}', archive.name);
    await installWorker(
      WorkerInstallRequest(
        artifact: artifact,
        cacheRoot: arguments[2],
        archiveUrl: Uri.parse(url),
      ),
    );
  }
}
