/// The construction cases of the browser mount matrix.
///
/// The helper builds the sources a record's seeds describe and opens the
/// mounts its arguments name. It runs no feed: the execution helper arrives
/// with the mount table.
library;

import 'package:dart_monty/dart_monty.dart' show MountMode;
import 'package:dart_monty/src/core/mount/directory_source.dart';
import 'package:dart_monty/src/core/mount/mount_dir.dart';

import 'browser_mount_records.dart';

/// The construction cases of the portable records.
///
/// The cases are the records whose identifier names the construction group.
List<Map<String, Object?>> browserMountConstructionRecords() {
  final records = <Map<String, Object?>>[];
  for (final record in portableBrowserMountRecords()) {
    if ((record['id']! as String).startsWith('construction.')) {
      records.add(record);
    }
  }

  return records;
}

/// The sources a record's seeds describe.
///
/// The caller closes the sources it receives.
List<DirectorySource> browserMountSources(Map<String, Object?> record) {
  final sources = <DirectorySource>[];
  for (final seed in _maps(record['seeds'])) {
    final files = <String, List<int>>{};
    for (final entry in (seed['files']! as Map<String, Object?>).entries) {
      files[entry.key] = (entry.value! as List<Object?>).cast<int>();
    }
    final directories = (seed['directories']! as List<Object?>)
        .cast<String>()
        .toSet();
    sources.add(
      DirectorySource.memory(files: files, directories: directories),
    );
  }

  return sources;
}

/// The outcome of one mount construction.
///
/// A construction that fails carries the error it raised; a construction that
/// succeeds carries the mount it opened.
final class MountConstruction {
  const MountConstruction.success(this.sources, this.mount) : error = null;

  const MountConstruction.failure(this.sources, this.error) : mount = null;

  /// The sources the construction borrowed.
  final List<DirectorySource> sources;

  /// The opened mount, absent when the construction failed.
  final MountDir? mount;

  /// The error the construction raised, absent when it succeeded.
  final Object? error;
}

/// Opens the mount a record names over the sources its seeds describe.
///
/// The record's mount arguments are the ones the pinned constructor takes.
MountConstruction browserMountConstruction(Map<String, Object?> record) {
  final sources = browserMountSources(record);
  final spec = _maps(record['mounts']).first;
  final source = sources[spec['source']! as int];
  final virtualPath = spec['virtualPath']! as String;
  final writeBytesLimit = spec['writeBytesLimit'] as int?;
  final memoryUsageLimit = spec['memoryUsageLimit'] as int?;

  try {
    final mode = browserMountMode(spec['mode']! as String);
    final mount = memoryUsageLimit == null
        ? MountDir.fromSource(
            source: source,
            virtualPath: virtualPath,
            mode: mode,
            writeBytesLimit: writeBytesLimit,
          )
        : MountDir.fromSource(
            source: source,
            virtualPath: virtualPath,
            mode: mode,
            writeBytesLimit: writeBytesLimit,
            memoryUsageLimit: memoryUsageLimit,
          );

    return MountConstruction.success(sources, mount);
  } on Object catch (error) {
    return MountConstruction.failure(sources, error);
  }
}

/// The maps one record field holds.
List<Map<String, Object?>> _maps(Object? value) =>
    (value! as List<Object?>).cast<Map<String, Object?>>();

/// Parses a mode spelling from a browser mount fixture. An unknown spelling
/// raises upstream's refusal, which the invalid-mode records expect.
MountMode browserMountMode(String value) => switch (value) {
  'read-only' => MountMode.readOnly,
  'read-write' => MountMode.readWrite,
  'overlay' => MountMode.overlay,
  _ => throw ArgumentError(
    "Invalid mode '$value', expected 'read-only', 'read-write', or 'overlay'",
  ),
};
