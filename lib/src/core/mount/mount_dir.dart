/// A host directory capability served by upstream monty-fs.
library;

import 'dart:async';

import 'package:dart_monty/src/core/mount/directory_source.dart';
import 'package:dart_monty/src/core/mount/mount_mode.dart';
import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/protocol/mount/mount_configuration.dart';
import 'package:dart_monty/src/protocol/mount/mount_failure.dart';
import 'package:dart_monty/src/protocol/native_mount_unavailable_exception.dart';
import 'package:dart_monty/src/protocol/raised_record.dart';
import 'package:dart_monty/src/transport/mount/directory_capability.dart';
import 'package:dart_monty/src/transport/mount/mount_feed_table.dart';
import 'package:dart_monty/src/transport/mount/mount_transport_admission.dart';
import 'package:dart_monty/src/transport/mount/native_mount_service.dart';
import 'package:dart_monty/src/transport/mount/source_mount_binding.dart';
import 'package:dart_monty/src/transport/mount/source_mount_table.dart';

/// Maps a native host directory or in-memory source into Python's filesystem.
///
/// The native finalizer releases an abandoned native root. A native capability
/// belongs to its creating isolate and must be used there.
///
/// This sample uses `example/core/13_browser_mounts.dart`.
///
/// ```dart
/// final source = DirectorySource.memory(
///   files: {'notes/readme.txt': 'read me'.codeUnits},
/// );
/// final mount = MountDir.fromSource(
///   source: source,
///   virtualPath: '/readonly',
///   mode: .readOnly,
/// );
/// try {
///   await Monty.withPool((pool) => pool.withSession(
///     (session) => session.feedRun(
///       '''
/// from pathlib import Path
/// Path('/readonly/notes/readme.txt').read_text()
/// ''',
///       mount: [mount],
///     ),
///   ));
/// } finally {
///   mount.close();
///   source.close();
/// }
/// ```
final class MountDir {
  /// Opens a host directory capability at a normalized virtual path.
  ///
  /// Overlay writes disappear when their feed ends. Read-only writes raise
  /// `PermissionError` with errno 30. Read-write writes persist on the host.
  /// [writeBytesLimit] and [memoryUsageLimit] bound each feed.
  /// The service is the `build_worker: true` hook asset or the library beside
  /// the package worker in `lib/src/bin/<os>-<arch>/`. The constructor throws
  /// [NativeMountUnavailableException] on the web or without that service,
  /// [ArgumentError]
  /// for an invalid path, and [RangeError] for a negative limit.
  MountDir({
    required String hostPath,
    required String virtualPath,
    // mount_lifecycle_io_test.dart opens MountDir without an explicit mode.
    // ignore: unnecessary-optional-parameters
    this.mode = MountMode.overlay,
    // example/core/12_mount_dir.dart supplies a per-feed write limit.
    // ignore: never-passed-parameters
    int? writeBytesLimit,
    // mount_io_test.dart supplies the mount memory budget.
    // ignore: never-passed-parameters
    int memoryUsageLimit = 100000000,
  }) : _writeBytesLimit = writeBytesLimit,
       _memoryUsageLimit = memoryUsageLimit,
       _root = (() {
         final root = NativeMountRoot(
           hostPath: hostPath,
           virtualPath: virtualPath,
           mode: mode.wireValue,
           writeBytesLimit: writeBytesLimit,
           memoryUsageLimit: memoryUsageLimit,
         );
         // A generative constructor must initialise these final fields here.
         // Rebind only its local path parameters to the single opened root's
         // canonical paths; neither a second open nor a redirect is needed.
         hostPath = root.hostPath;
         virtualPath = root.virtualPath;

         return root;
       })(),
       _hostPath = hostPath,
       virtualPath = virtualPath;

  /// Opens a mount over an in-memory directory source.
  ///
  /// The source is borrowed: the mount reads it and, in a read-write feed,
  /// writes to it, and closing the mount leaves the source open. The virtual
  /// path is normalized, and [writeBytesLimit] and [memoryUsageLimit] bound
  /// each feed. A negative budget raises [RangeError], and a virtual path
  /// that is not absolute raises [ArgumentError].
  factory MountDir.fromSource({
    required DirectorySource source,
    required String virtualPath,
    MountMode mode = MountMode.overlay,
    int? writeBytesLimit,
    int memoryUsageLimit = 100000000,
  }) {
    final configuration = MountConfiguration(
      virtualPath: virtualPath,
      mode: mode.wireValue,
      writeBytesLimit: writeBytesLimit,
      memoryUsageLimit: memoryUsageLimit,
    );

    return MountDir._source(
      source,
      virtualPath: configuration.virtualPath,
      mode: mode,
      writeBytesLimit: configuration.writeBytesLimit,
      memoryUsageLimit: configuration.memoryUsageLimit,
    );
  }

  MountDir._source(
    DirectorySource source, {
    required this.virtualPath,
    required this.mode,
    required int? writeBytesLimit,
    required int memoryUsageLimit,
  }) : _writeBytesLimit = writeBytesLimit,
       _memoryUsageLimit = memoryUsageLimit,
       _root = null,
       _hostPath = null,
       _source = source,
       _capability = directorySourceCapability(source);

  /// Normalised absolute virtual path, retained after close.
  final String virtualPath;

  /// The selected access mode.
  final MountMode mode;

  /// Maximum cumulative bytes written per feed, or null for no limit.
  /// Exceeding it raises `OSError`.
  final int? _writeBytesLimit;

  /// Mount memory budget for overlay data and transient directory listings.
  ///
  /// The default is 100000000 bytes.
  /// Exceeding it raises `MemoryError`.
  // Divergence: C-16: The default memory usage limit is 100000000 bytes, where upstream's default is 50000000 bytes (upstream crates/monty-python/src/mount.rs:84 at 1.5.0)
  final int _memoryUsageLimit;

  /// The opened native root, absent for a source mount.
  final NativeMountRoot? _root;

  /// The canonical host path, absent for a source mount.
  final String? _hostPath;

  /// The identity of the borrowed source's capability, absent for a native
  /// mount. Held untyped: the mount borrows it and never releases it.
  Object? _capability;

  /// The borrowed source, absent for a native mount. Held untyped for the
  /// same reason: the mount never releases it.
  Object? _source;

  /// Whether the mount refuses further feeds.
  bool _closed = false;

  /// Canonical path of the opened directory, or null for a source mount.
  String? get hostPath => _hostPath;

  /// The in-memory source the mount reads, or null for a native mount.
  DirectorySource? get source => _directorySource(_source);

  /// Prevents new feeds from using the capability and safely repeats.
  ///
  /// Feeds already running retain their opened root. Closing a source mount
  /// leaves the borrowed source open, and another mount over that source
  /// keeps working.
  void close() {
    _root?.close();
    _closed = true;
  }

  @override
  String toString() {
    final path = _hostPath;
    if (path != null) {
      return "MountDir(host_path='$path', "
          "virtual_path='$virtualPath', mode='${mode.wireValue}')";
    }

    return "MountDir(virtual_path='$virtualPath', mode='${mode.wireValue}')";
  }
}

/// Creates a feed's private table from the mounts' opened capabilities.
/// No table means no path validation or routing before the OS handler.
///
/// The transport admits the list before any source is acquired: a transport
/// that does not support source mounts refuses the feed.
MountFeedTable? beginMountFeed(List<MountDir> mounts) {
  if (mounts.isEmpty) {
    return null;
  }
  admitMountFeed(mounts);
  final bindings = _sourceBindings(mounts);

  try {
    return bindings == null
        ? MountFeedTable.native(_nativeRoots(mounts))
        : SourceMountTable(bindings);
    // Divergence: Source admission wraps ValueError in the public runtime error type (upstream crates/monty-python/src/mount.rs:190 at 9ccbaffd)
  } on MountFailure catch (failure) {
    throw recordError(RaisedRecord(failure.excType, failure.message, const []));
  }
}

/// The roots of a feed's native mounts.
List<NativeMountRoot> _nativeRoots(List<MountDir> mounts) => [
  for (final mount in mounts)
    if (mount._capability == null)
      mount._root ?? (throw StateError('a source mount has no native root')),
];

/// The bindings of a feed's source mounts, or null when one is native.
List<SourceMountBinding>? _sourceBindings(List<MountDir> mounts) {
  final bindings = <SourceMountBinding>[];
  for (final mount in mounts) {
    final capability = _directoryCapability(mount._capability);
    if (capability == null) return null;
    bindings.add(
      SourceMountBinding(
        configuration: MountConfiguration(
          virtualPath: mount.virtualPath,
          mode: mount.mode.wireValue,
          writeBytesLimit: mount._writeBytesLimit,
          memoryUsageLimit: mount._memoryUsageLimit,
        ),
        capability: capability,
        closed: mount._closed,
      ),
    );
  }

  return bindings;
}

/// Checks that the transport admits the mounts of one feed.
///
/// The refusal comes before the feed prepares anything, so a transport that
/// does not support the mounts leaves the session untouched.
void admitMountFeed(List<MountDir> mounts) {
  var hasSource = false;
  var hasNative = false;
  for (final mount in mounts) {
    if (mount._capability != null) {
      hasSource = true;
    } else {
      hasNative = true;
    }
  }

  platformMountTransportAdmission(
    _mountTransportName(Zone.current[#sessionMountTransport]),
  ).checkMountList(hasSource: hasSource, hasNative: hasNative);
}

DirectorySource? _directorySource(Object? value) => switch (value) {
  final DirectorySource matchedSource => matchedSource,
  null => null,
  _ => throw StateError('Expected a directory source'),
};

DirectoryCapability? _directoryCapability(Object? value) => switch (value) {
  final DirectoryCapability matchedCapability => matchedCapability,
  null => null,
  _ => throw StateError('Expected a directory capability'),
};

String? _mountTransportName(Object? value) => value as String?;
