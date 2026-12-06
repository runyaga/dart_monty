/// A directory source the sandbox can mount, held in memory.
library;

import 'package:dart_monty/src/protocol/mount/directory_tree.dart';
import 'package:dart_monty/src/transport/mount/directory_capability.dart';
import 'package:dart_monty/src/transport/mount/directory_lease.dart';

/// An owned in-memory directory that a mount exposes on any transport.
///
/// A source copies its seed into storage it owns, so later changes to the
/// caller's collections do not reach it. The seed paths are relative to the
/// root directory, and the root directory is the empty path. The source
/// holds the seed's bytes against a storage limit and reports them through
/// [tree].
final class DirectorySource {
  /// Opens a source over an in-memory directory tree.
  ///
  /// The [files] map holds the seeded files, keyed by their root-relative
  /// path, and [directories] holds the seeded directories. The seed is
  /// copied into source-owned storage. An empty file path raises
  /// [ArgumentError].
  /// The empty directory path represents the root. A seed path that is
  /// absolute or carries a "." or ".." component, a NUL, a trailing separator
  /// or an unpaired surrogate raises [ArgumentError], a seed byte outside 0
  /// through 255 raises [RangeError], and a seed larger than
  /// [storageBytesLimit] raises [RangeError].
  factory DirectorySource.memory({
    Map<String, List<int>> files = const {},
    Set<String> directories = const {},
    int storageBytesLimit = 100000000,
  }) {
    final capability = DirectoryCapability.memory(
      files: files,
      directories: directories,
      storageBytesLimit: storageBytesLimit,
    );

    return DirectorySource._(capability.acquire, capability.close, capability);
  }

  const DirectorySource._(this._acquire, this._close, this._capabilityIdentity);

  // The capability's operations are held as functions: a member typed with a
  // transport type would carry the transport layer into the exported API.
  final DirectoryLease Function() _acquire;
  final void Function() _close;

  // The capability's identity, held beside its operations for the same
  // reason: the mount that borrows the source needs the capability, and a
  // typed member would carry the transport layer into the exported API.
  final Object _capabilityIdentity;

  /// Returns the source's files and directories at this moment.
  ///
  /// The paths are canonical root-relative paths, and the root directory is
  /// the empty path. The bytes are copies, so the caller cannot reach the
  /// source's storage through them. A closed source raises [StateError].
  DirectoryTree tree() {
    final lease = _acquire();
    try {
      return lease.snapshot();
    } finally {
      lease.close();
    }
  }

  /// Releases the source.
  ///
  /// Later [tree] calls raise [StateError]. Repeated calls succeed.
  void close() => _close();
}

/// Returns the capability behind [source] without acquiring it.
///
/// The mount that borrows the source opens its feed table from the
/// capability. The capability stays the source's: the source owns it and
/// closes it, and the mount borrows it.
DirectoryCapability directorySourceCapability(DirectorySource source) =>
    switch (source._capabilityIdentity) {
      final DirectoryCapability capability => capability,
      _ => throw StateError('Expected a directory capability'),
    };
