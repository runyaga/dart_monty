/// Owned directory capabilities for browser mounts.
///
/// A capability holds a directory object, not a path resolved again, so its
/// identity stays stable across renames.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/mount/directory_entry.dart';
import 'package:dart_monty/src/protocol/mount/directory_tree.dart';
import 'package:dart_monty/src/transport/mount/directory_lease.dart';
import 'package:dart_monty/src/transport/mount/directory_mutations.dart';
import 'package:dart_monty/src/transport/mount/seed_path_trie.dart';
import 'package:meta/meta.dart';

part 'memory_directory.dart';
part 'memory_directory_capability.dart';
part 'memory_directory_lease.dart';
part 'memory_directory_mutations.dart';
part 'memory_directory_node.dart';
part 'memory_directory_seed.dart';
part 'memory_directory_storage.dart';

/// A retained directory object that a mount can hold.
@internal
abstract interface class DirectoryCapability {
  /// Opens a capability over an in-memory directory tree.
  ///
  /// The seed paths are relative to the root directory, and the root
  /// directory is the empty path. The seed bytes are copied into the
  /// capability's own storage.
  factory DirectoryCapability.memory({
    required Map<String, List<int>> files,
    required Set<String> directories,
    required int storageBytesLimit,
  }) => _MemoryDirectoryCapability(
    _seedDirectory(files, directories, storageBytesLimit),
  );

  /// Acquires a lease over the retained directory.
  ///
  /// Every lease retains the same directory object, so the identity of the
  /// directory does not change between acquisitions.
  DirectoryLease acquire();

  /// Closes the capability.
  ///
  /// Later acquisitions fail. The leases granted before the close keep
  /// their directory. Repeated calls succeed.
  void close();
}
