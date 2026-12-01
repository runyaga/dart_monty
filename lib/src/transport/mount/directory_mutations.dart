/// The mutations of a leased in-memory directory.
library;

import 'package:dart_monty/src/transport/mount/directory_lease.dart'
    show DirectoryMutationFailure;
import 'package:meta/meta.dart';

/// The writes one lease serves over its directory.
///
/// The lease's `mutations` getter answers these. A refused
/// mutation raises a [DirectoryMutationFailure], and a closed lease raises
/// [StateError].
@internal
abstract interface class DirectoryMutations {
  /// Replaces the file at [path] with [bytes].
  ///
  /// The file is created when it is missing, and a file that is already
  /// there keeps its place in the tree. The bytes are copied into the
  /// directory's own storage. A path that names a directory, a path whose
  /// parent names no directory and a path below a file are refused with a
  /// [DirectoryMutationFailure]. A closed lease raises [StateError].
  void replaceFile(String path, List<int> bytes);

  /// Creates the directory at [path].
  ///
  /// The missing parents of the path are created when [parents] is true,
  /// and a directory that is already there is accepted when [existOk] is
  /// true. A file that is already there is always refused. The directory
  /// takes its own storage of the source. A path that names a file, a path
  /// whose parent names a file and a path below a file are refused with a
  /// [DirectoryMutationFailure]. A closed lease raises [StateError].
  void createDirectory(
    String path, {
    required bool parents,
    required bool existOk,
  });

  /// Removes the file at [path].
  ///
  /// The storage of the file is released. A path that names no file and a
  /// path that names a directory are refused with a
  /// [DirectoryMutationFailure]. A closed lease raises [StateError].
  void removeFile(String path);

  /// Removes the empty directory at [path].
  ///
  /// The storage of the directory is released. A path that names no
  /// directory, a path that names a file and a directory that holds entries
  /// are refused with a [DirectoryMutationFailure]. A closed lease raises
  /// [StateError].
  void removeDirectory(String path);

  /// Renames the entry at [source] to [destination].
  ///
  /// The entry keeps its bytes and its children, and every entry below it
  /// takes the path it holds after the move. The storage of the source is
  /// checked before the move is published, so a refused rename leaves the
  /// source as it was. A path that names no entry, a destination whose parent
  /// names no directory, a destination below a file, a destination that names
  /// a directory where the source names a file, a destination that names a
  /// file where the source names a directory, a destination that holds
  /// entries and a destination below the source are refused with a
  /// [DirectoryMutationFailure]. A closed lease raises [StateError].
  void rename(String source, String destination);
}
