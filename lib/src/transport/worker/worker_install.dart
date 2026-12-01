/// Installs verified published worker artifacts into the per-user cache.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:dart_monty/src/transport/worker/worker_cache.dart';
import 'package:dart_monty/src/transport/worker/worker_fingerprint.dart';
import 'package:dart_monty/src/transport/worker/worker_install_request.dart';
import 'package:dart_monty/src/transport/worker/worker_install_result.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest.dart';
import 'package:path/path.dart' as path;

export 'package:dart_monty/src/transport/worker/worker_install_fetcher.dart';
export 'package:dart_monty/src/transport/worker/worker_install_request.dart';
export 'package:dart_monty/src/transport/worker/worker_install_result.dart';

/// Explains a recoverable worker installation failure.
// worker_install_test.dart expects WorkerInstallError from installWorker.
// ignore: prefer-match-file-name
final class WorkerInstallError implements Exception {
  /// Creates an installation failure.
  const WorkerInstallError(this.message);

  /// Explains the failing URL or path and a remedy.
  // worker_install_test.dart asserts the message of an installation failure.
  // ignore: unnecessarily-public-code
  final String message;

  @override
  String toString() => 'Worker installation failed: $message';
}

/// Backwards-compatible name for an installation result.
// hook/build.dart and worker_install_test.dart name the installation result.
// ignore: unnecessarily-public-code
typedef WorkerInstall = WorkerInstallResult;

/// Installs [request]'s worker archive into its cache.
// hook/build.dart calls installWorker to populate the worker cache.
// ignore: unnecessarily-public-code, unused-code
Future<WorkerInstall> installWorker(WorkerInstallRequest request) async {
  final archive = _requiredArchive(request.artifact);
  await _createCacheRoot(request.cacheRoot);
  final installedPath = workerCacheFile(request.cacheRoot, request.artifact);
  final existing = await _existingInstall(
    installedPath,
    request.artifact,
    request.manifestVersion,
  );
  if (existing != null) return existing;
  await _sweepStaging(request.cacheRoot, request.staleAfter);
  final lock = await _acquireLock(
    request,
    request.artifact.sha256,
    installedPath,
  );
  if (lock == null) return _alreadyInstalled(installedPath);

  return _installWithLock(request, archive, installedPath, lock);
}

Future<WorkerInstall> _installWithLock(
  WorkerInstallRequest request,
  WorkerArchive archive,
  String installedPath,
  _HeldLock lock,
) async {
  Directory? staging;
  try {
    final existing = await _existingInstall(
      installedPath,
      request.artifact,
      request.manifestVersion,
    );
    if (existing != null) return existing;
    staging = await _createStaging(request);
    await _stageWorker(request, archive, staging);
    final published = await _publishStaging(
      staging,
      request.cacheRoot,
      request.artifact,
    );

    return await _completeInstall(
      installedPath,
      request.artifact,
      request.manifestVersion,
      published,
    );
  } on WorkerInstallError {
    rethrow;
  } on Object catch (error) {
    throw WorkerInstallError(
      'cache ${request.cacheRoot} could not install ${request.archiveUrl} '
      '($error); check the archive and grant write access or set HOME.',
    );
  } finally {
    if (staging != null) await _deleteBestEffort(staging);
    await _releaseLock(lock);
  }
}

Future<WorkerInstall> _completeInstall(
  String installedPath,
  WorkerArtifact artifact,
  String? manifestVersion,
  bool published,
) async {
  final file = File(installedPath);
  final observed = statWorkerFingerprint(
    file,
    workerEntryKey(artifact, version: manifestVersion),
  );
  await _verifyInstalledFile(file, artifact);
  _writeFingerprintBestEffort(file, observed);

  return WorkerInstall(
    path: installedPath,
    alreadyInstalled: !published,
    downloaded: true,
  );
}

WorkerArchive _requiredArchive(WorkerArtifact artifact) {
  final archive = artifact.archive;
  if (archive != null) return archive;
  throw WorkerInstallError(
    'artifact ${artifact.file} has no archive; publish a gzip archive in the '
    'worker manifest.',
  );
}

Future<WorkerInstall?> _existingInstall(
  String installedPath,
  WorkerArtifact artifact,
  String? manifestVersion,
) async {
  final file = File(installedPath);
  final observed = statWorkerFingerprint(
    file,
    workerEntryKey(artifact, version: manifestVersion),
  );
  if (!await _validFile(installedPath, artifact)) return null;
  _writeFingerprintBestEffort(file, observed);

  return _alreadyInstalled(installedPath);
}

void _writeFingerprintBestEffort(
  File file,
  WorkerFingerprint? observed,
) {
  if (observed == null) return;
  try {
    writeWorkerFingerprint(file, observed);
  } on FileSystemException {
    // A verified worker remains usable when its cache is read-only.
  }
}

WorkerInstall _alreadyInstalled(String installedPath) => WorkerInstall(
  path: installedPath,
  alreadyInstalled: true,
  downloaded: false,
);

Future<void> _stageWorker(
  WorkerInstallRequest request,
  WorkerArchive archive,
  Directory staging,
) async {
  final artifact = request.artifact;
  final archiveBytes = await _downloadArchive(request, archive);
  final workerBytes = await _unpackArchive(
    request.archiveUrl,
    archiveBytes,
    artifact.bytes,
  );
  _verifyBytes(
    workerBytes,
    artifact.bytes,
    artifact.sha256,
    request.archiveUrl,
    'unpacked worker',
  );
  final stagedFile = File(path.join(staging.path, artifact.file));
  await stagedFile.writeAsBytes(workerBytes, flush: true);
  await _makeExecutable(stagedFile);
  await _verifyInstalledFile(stagedFile, artifact);
}

/// Resolves an artifact archive URL from manifest and mirror settings.
// hook/build.dart resolves the archive URL of every worker target.
// ignore: unnecessarily-public-code, unused-code
Uri workerArchiveUrl({
  required WorkerManifest manifest,
  required String target,
  required WorkerArtifact artifact,
  String? mirrorOverride,
}) {
  final archive = artifact.archive;
  if (archive == null) {
    throw WorkerInstallError(
      'artifact ${artifact.file} has no archive; publish an archive first.',
    );
  }
  final mirror = mirrorOverride ?? manifest.mirror ?? _defaultWorkerMirror;
  final tag = manifest.version;
  if (mirror.contains('{tag}') && tag == null) {
    throw WorkerInstallError(
      'mirror $mirror requires a release tag; set manifest.version or use a '
      'mirror without {tag}.',
    );
  }
  if (_containsTemplate(mirror)) {
    final values = {
      'tag': tag ?? '',
      'target': target,
      'archive': archive.name,
    };

    return Uri.parse(_replaceTemplate(mirror, values));
  }
  final encoded = [
    if (tag != null) _segment(tag),
    _segment(target),
    _segment(archive.name),
  ];
  final base = mirror.endsWith('/')
      ? mirror.substring(0, mirror.length - 1)
      : mirror;

  return Uri.parse('$base/${encoded.join('/')}');
}

/// Converts hook target names to a worker manifest target key.
// hook/build.dart names the hook target from the host platform.
// ignore: unnecessarily-public-code, unused-code
String hookWorkerHostKey(String os, String arch) =>
    '${os.toLowerCase()}-${arch.toLowerCase()}';

/// Copies a verified library file into a hook output directory.
// hook/build.dart copies the verified library into the hook output.
// ignore: unnecessarily-public-code, unused-code
Future<void> copyVerifiedLibrary({
  required File source,
  required File destination,
  required WorkerArtifact artifact,
}) async {
  final temporary = File(
    '${destination.path}.tmp-$pid-${DateTime.now().microsecondsSinceEpoch}',
  );
  try {
    await verifyWorkerFile(source, artifact);
    await destination.parent.create(recursive: true);
    await source.copy(temporary.path);
    await verifyWorkerFile(temporary, artifact);
    await temporary.rename(destination.path);
    await verifyWorkerFile(destination, artifact);
  } on Object catch (error) {
    if (temporary.existsSync()) await _deleteFileBestEffort(temporary);
    if (error is WorkerInstallError) rethrow;
    throw WorkerInstallError(
      'library copy to ${destination.path} failed ($error); grant write '
      'access and rebuild.',
    );
  }
}

Future<void> _createCacheRoot(String root) async {
  try {
    await Directory(root).create(recursive: true);
  } on Object catch (error) {
    throw WorkerInstallError(
      'cache root $root cannot be created or written ($error); grant write '
      'access or set HOME.',
    );
  }
}

Future<bool> _validFile(String filePath, WorkerArtifact artifact) async {
  try {
    final file = File(filePath);
    await _verifyInstalledFile(file, artifact);

    return true;
  } on WorkerVerifyError {
    return false;
  } on WorkerInstallError {
    return false;
  } on FileSystemException {
    return false;
  }
}

Future<({File file, WorkerFingerprint? observed})?> _validFingerprint(
  String filePath,
  WorkerArtifact artifact,
  String? manifestVersion,
) async {
  final file = File(filePath);
  final observed = statWorkerFingerprint(
    file,
    workerEntryKey(artifact, version: manifestVersion),
  );
  if (!await _validFile(filePath, artifact)) return null;

  return (file: file, observed: observed);
}

Future<void> _verifyInstalledFile(File file, WorkerArtifact artifact) async {
  await verifyWorkerFile(file, artifact);
  if (!Platform.isWindows && !_isExecutable(file)) {
    throw WorkerInstallError(
      'worker file ${file.path} is not executable; grant execute permission '
      'or reinstall the cache entry.',
    );
  }
}

bool _isExecutable(File file) => file.statSync().mode & 0x49 != 0;

Future<_HeldLock?> _acquireLock(
  WorkerInstallRequest request,
  String digest,
  String installedPath,
) async {
  final lock = Directory(path.join(request.cacheRoot, '.lock-$digest'));
  final deadline = DateTime.now().add(request.lockWait);
  while (true) {
    final held = await _tryAcquireLock(request, lock);
    if (held != null) return held;
    final verified = await _validFingerprint(
      installedPath,
      request.artifact,
      request.manifestVersion,
    );
    if (verified != null) {
      _writeFingerprintBestEffort(verified.file, verified.observed);

      return null;
    }
    await _breakStaleLock(lock, digest, request.lockStaleAfter);
    _checkLockDeadline(lock, deadline);
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<_HeldLock?> _tryAcquireLock(
  WorkerInstallRequest request,
  Directory lock,
) async {
  if (lock.existsSync()) return null;
  try {
    await lock.create();
  } on FileSystemException {
    return null;
  }
  final token = _lockToken();
  final ownsLock = await _writeOwner(lock, token, request.cacheRoot);
  if (!ownsLock) return null;
  if (_lockOwner(lock)?.token == token) {
    return (directory: lock, token: token);
  }
  throw WorkerInstallError(
    'cache ${request.cacheRoot} could not retain its installation lock; '
    'retry the installation.',
  );
}

Future<void> _breakStaleLock(
  Directory lock,
  String digest,
  Duration staleAfter,
) async {
  final held = await _tryAcquireBreakLock(lock.parent, digest);
  if (held == null) return;
  try {
    await _reclaimStaleLock(lock, staleAfter);
  } finally {
    await _releaseLock(held);
  }
}

/// Removes [lock] when no live installer owns it.
///
/// The lock is claimed by renaming it aside before its staleness is decided
/// again, so a replacement that appears while the decision is made is put
/// back instead of being deleted under its new owner.
Future<void> _reclaimStaleLock(
  Directory lock,
  Duration staleAfter,
) async {
  if (!await _isStaleLock(lock, staleAfter)) return;
  final claimed = await _claimDirectory(lock);
  if (claimed == null) return;
  if (await _isStaleLock(claimed, staleAfter)) {
    await _deleteBestEffort(claimed);

    return;
  }
  await _restoreClaimedLock(claimed, lock);
}

Future<_HeldLock?> _tryAcquireBreakLock(Directory root, String digest) async {
  final breaker = Directory(path.join(root.path, '.break-$digest'));
  if (breaker.existsSync()) {
    await _reclaimStaleLock(breaker, _breakLockStaleAfter);

    return null;
  }
  try {
    await breaker.create();
  } on FileSystemException {
    return null;
  }
  final token = _lockToken();
  if (!await _writeOwner(breaker, token, root.path)) return null;

  return (directory: breaker, token: token);
}

/// Claims [directory] by renaming it aside.
///
/// Returns the claimed directory, or null when the directory disappeared
/// before it could be claimed.
Future<Directory?> _claimDirectory(Directory directory) async {
  final claimed = Directory(
    '${directory.parent.path}/.stale-lock-$pid-'
    '${DateTime.now().microsecondsSinceEpoch}',
  );
  if (!await _renameQuietly(directory, claimed.path)) return null;

  return claimed;
}

/// Puts a claimed lock back where its owner expects to find it.
Future<void> _restoreClaimedLock(Directory claimed, Directory lock) async {
  await _renameQuietly(claimed, lock.path);
}

/// Renames [directory] to [target], reporting whether the move happened.
Future<bool> _renameQuietly(Directory directory, String target) async {
  try {
    await directory.rename(target);
  } on FileSystemException {
    return false;
  }

  return true;
}

void _checkLockDeadline(Directory lock, DateTime deadline) {
  if (!DateTime.now().isAfter(deadline)) return;
  throw WorkerInstallError(
    'lock directory ${lock.path} remained busy; wait for its owner or remove '
    'it after confirming it is stale.',
  );
}

/// Reports whether [lock] was abandoned by its owner.
///
/// A lock that disappeared is never stale: another installer may have put a
/// live one in its place while the staleness was decided.
Future<bool> _isStaleLock(Directory lock, Duration staleAfter) async {
  final stat = lock.statSync();
  if (stat.type == FileSystemEntityType.notFound) return false;
  final age = DateTime.now().difference(stat.modified);
  final owner = _lockOwner(lock);

  return _ownerIsStale(owner, age, staleAfter);
}

_Owner? _lockOwner(Directory lock) {
  return _ownerFile(File(path.join(lock.path, 'owner')));
}

_Owner? _ownerFile(File owner) {
  try {
    final fields = owner.readAsStringSync().trim().split(RegExp(r'\s+'));
    final processId = int.tryParse(fields.firstOrNull ?? '');
    if (processId == null) return null;

    return (processId: processId, token: fields.elementAtOrNull(1));
  } on FileSystemException {
    return null;
  }
}

/// Claims [directory] by writing its owner metadata exclusively.
///
/// Returns false when another installer claimed the directory first or when
/// the directory disappeared while the metadata was written. Both outcomes
/// mean the claim was lost, not that the cache is broken.
Future<bool> _writeOwner(
  Directory directory,
  String token,
  String cacheRoot,
) async {
  try {
    final owner = File(path.join(directory.path, 'owner'));
    if (!await _writeOwnerFile(owner, token)) return false;

    return true;
  } on Object catch (error) {
    await _deleteOwnedDirectory(directory, token);
    throw WorkerInstallError(
      'cache $cacheRoot could not write owner metadata ($error); grant write '
      'access or set HOME.',
    );
  }
}

/// Writes the owner metadata of the claiming installer.
///
/// The file is created exclusively, so exactly one installer can own the
/// directory, and a directory that vanished mid-claim is a lost race.
Future<bool> _writeOwnerFile(File owner, String token) async {
  try {
    await owner.create(exclusive: true);
    await owner.writeAsString('$pid $token', flush: true);

    return true;
  } on PathExistsException {
    return false;
  } on PathNotFoundException {
    return false;
  }
}

Future<void> _deleteOwnedDirectory(Directory directory, String token) async {
  final ownerToken = _lockOwner(directory)?.token;
  if (ownerToken != null && ownerToken != token) return;
  await _deleteBestEffort(directory);
}

Future<Directory> _createStaging(WorkerInstallRequest request) async {
  final root = request.cacheRoot;
  final staging = Directory(
    path.join(root, '.staging-$pid-${DateTime.now().microsecondsSinceEpoch}'),
  );
  try {
    await staging.create();
  } on Object catch (error) {
    throw WorkerInstallError(
      'cache $root could not create staging ($error); grant write access or '
      'set HOME.',
    );
  }
  final ownsStaging = await _writeOwner(staging, 'staging', root);
  if (!ownsStaging) {
    await _deleteBestEffort(staging);
    throw WorkerInstallError(
      'cache $root already contains staging owner metadata; retry the '
      'installation.',
    );
  }

  return staging;
}

Future<List<int>> _downloadArchive(
  WorkerInstallRequest request,
  WorkerArchive archive,
) async {
  final bytes = <int>[];
  try {
    await for (final chunk in request.fetcher(request.archiveUrl)) {
      bytes.addAll(chunk);
      if (bytes.length > archive.bytes) {
        throw WorkerInstallError(
          'archive URL ${request.archiveUrl} exceeds ${archive.bytes} bytes; '
          'publish the declared archive or correct its manifest.',
        );
      }
    }
  } on WorkerInstallError {
    rethrow;
  } on Object catch (error) {
    throw WorkerInstallError(
      'archive URL ${request.archiveUrl} could not be read ($error); check '
      'the mirror and retry.',
    );
  }
  _verifyBytes(
    bytes,
    archive.bytes,
    archive.sha256,
    request.archiveUrl,
    'archive',
  );

  return bytes;
}

Future<List<int>> _unpackArchive(
  Uri url,
  List<int> archive,
  int maximumSize,
) async {
  final unpacked = <int>[];
  try {
    await for (final chunk in gzip.decoder.bind(Stream.value(archive))) {
      if (unpacked.length + chunk.length > maximumSize) {
        throw WorkerInstallError(
          'unpacked worker from $url exceeds $maximumSize bytes; publish the '
          'declared worker or correct its manifest.',
        );
      }
      unpacked.addAll(chunk);
    }

    return unpacked;
  } on WorkerInstallError {
    rethrow;
  } on Object catch (error) {
    throw WorkerInstallError(
      'archive URL $url is not valid gzip ($error); publish a gzip archive.',
    );
  }
}

void _verifyBytes(
  List<int> bytes,
  int expectedSize,
  String expectedDigest,
  Uri url,
  String label,
) {
  if (bytes.length != expectedSize) {
    throw WorkerInstallError(
      '$label from $url has ${bytes.length} bytes, expected $expectedSize; '
      'publish the complete archive and manifest.',
    );
  }
  final digest = sha256.convert(bytes).toString();
  if (digest != expectedDigest) {
    throw WorkerInstallError(
      '$label from $url has SHA-256 $digest, expected $expectedDigest; '
      'publish matching release assets.',
    );
  }
}

Future<void> _makeExecutable(File file) async {
  if (Platform.isWindows) return;
  final result = await Process.run('chmod', ['755', file.path]);
  if (result.exitCode != 0) {
    throw WorkerInstallError(
      'worker file ${file.path} could not be made executable; grant write '
      'access or reinstall it.',
    );
  }
}

Future<bool> _publishStaging(
  Directory staging,
  String root,
  WorkerArtifact artifact,
) async {
  final finalDirectory = Directory(workerCacheDir(root, artifact));
  Directory? stale;
  if (finalDirectory.existsSync()) {
    if (await _validFile(workerCacheFile(root, artifact), artifact)) {
      await _deleteBestEffort(staging);

      return false;
    }
    stale = Directory(
      path.join(root, '.stale-$pid-${DateTime.now().microsecondsSinceEpoch}'),
    );
    await finalDirectory.rename(stale.path);
  }
  try {
    await staging.rename(finalDirectory.path);
  } on FileSystemException {
    if (await _validFile(workerCacheFile(root, artifact), artifact)) {
      await _deleteBestEffort(staging);

      return false;
    }
    rethrow;
  } finally {
    if (stale != null) await _deleteBestEffort(stale);
  }

  return true;
}

Future<void> _sweepStaging(String root, Duration staleAfter) async {
  try {
    final directory = Directory(root);
    await for (final child in directory.list(followLinks: false)) {
      if (child is! Directory || !_isSweepable(child)) continue;
      if (await _isStale(child, staleAfter)) await _deleteBestEffort(child);
    }
  } on Object {
    // Sweeping abandoned entries is opportunistic and must not block installs.
  }
}

bool _isSweepable(Directory directory) => RegExp(
  r'^\.(?:staging|stale|stale-lock)-\d+-',
).hasMatch(path.basename(directory.path));

Future<bool> _isStale(Directory directory, Duration staleAfter) {
  final age = DateTime.now().difference(directory.statSync().modified);
  final owner = _directoryOwner(directory);

  return _ownerIsStale(owner, age, staleAfter);
}

_Owner? _directoryOwner(Directory directory) =>
    _ownerFile(File(path.join(directory.path, 'owner')));

Future<bool> _ownerIsStale(
  _Owner? owner,
  Duration age,
  Duration staleAfter,
) async {
  if (owner == null) return age > staleAfter;

  return !await pidAlive(owner.processId);
}

/// Reports whether a process can still own an installation directory.
// worker_install_test.dart and _pid_alive_probe.dart exercise process liveness.
// ignore: unnecessarily-public-code
Future<bool> pidAlive(int processId) async {
  if (Platform.isWindows) return _windowsPidAlive(processId);
  try {
    return Process.killPid(processId, ProcessSignal.sigcont);
  } on ProcessException {
    return false;
  }
}

Future<bool> _windowsPidAlive(int processId) async {
  try {
    final result = await Process.run(
      'tasklist',
      _taskListArguments(processId),
    );

    return result.exitCode != 0 ||
        result.stdout.toString().contains('$processId');
  } on ProcessException {
    return true;
  }
}

List<String> _taskListArguments(int processId) => [
  '/FI',
  'PID eq $processId',
  '/NH',
  '/FO',
  'CSV',
];

Future<void> _deleteBestEffort(Directory directory) async {
  try {
    if (directory.existsSync()) await directory.delete(recursive: true);
  } on FileSystemException {
    // A competing process or antivirus scanner can own a temporary directory.
  }
}

Future<void> _releaseLock(_HeldLock lock) async {
  try {
    if (_lockOwner(lock.directory)?.token != lock.token) return;
    await lock.directory.delete(recursive: true);
  } on FileSystemException {
    // A replacement lock belongs to another installer.
  }
}

Future<void> _deleteFileBestEffort(File file) async {
  try {
    if (file.existsSync()) await file.delete();
  } on FileSystemException {
    // The caller reports the original copy failure.
  }
}

bool _containsTemplate(String value) =>
    RegExp(r'\{(?:tag|target|archive)\}').hasMatch(value);

String _replaceTemplate(String template, Map<String, String> values) {
  return template.replaceAllMapped(
    RegExp(r'\{(tag|target|archive)\}'),
    (match) => _segment(values[match.group(1)]!),
  );
}

String _segment(String value) {
  if (value.isEmpty || value == '.' || value == '..') {
    throw WorkerInstallError('URL segment $value is not a valid path segment.');
  }

  return Uri.encodeComponent(value);
}

String _lockToken() => List.generate(
  4,
  (_) => Random.secure().nextInt(1 << 32).toRadixString(16),
).join();

typedef _HeldLock = ({Directory directory, String token});

typedef _Owner = ({int processId, String? token});

const _defaultWorkerMirror =
    'https://github.com/runyaga/dart_monty/releases/download/{tag}/{archive}';

const _breakLockStaleAfter = Duration(seconds: 30);
