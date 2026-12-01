/// A retained lease over one opened directory.
library;

import 'dart:typed_data';

import 'package:dart_monty/src/protocol/mount/directory_entry.dart';
import 'package:dart_monty/src/protocol/mount/directory_tree.dart';
import 'package:dart_monty/src/transport/mount/directory_mutations.dart';
import 'package:meta/meta.dart';

/// A retained reference to an opened directory.
///
/// A lease keeps its directory alive after the capability that granted it
/// closes. Closing a lease releases its reference and rejects later
/// snapshots.
@internal
abstract interface class DirectoryLease {
  /// Returns the directory's files and directories at this moment.
  DirectoryTree snapshot();

  /// Returns the entry at [path], a canonical root-relative path.
  ///
  /// The root directory is the empty path. A missing entry, and an entry
  /// below a file, answer null. No content byte is copied.
  DirectoryEntry? lookup(String path);

  /// The names of the children of the directory at [path], in insertion
  /// order.
  ///
  /// The names borrow the tree, so a caller keeps them by copying them into
  /// its own list. A path that names no directory answers no names. A closed
  /// lease raises [StateError].
  Iterable<String> childNames(String path);

  /// Reads the file at [path] and returns its bytes.
  ///
  /// The bytes are a copy the caller owns. A file longer than
  /// [bytesLimit] is refused, and a path that names no file is refused. A
  /// closed lease raises [StateError].
  Uint8List readFile(String path, {required int bytesLimit});

  /// The mutations of the lease's directory.
  ///
  /// Reads and mutations sit behind two interfaces so each stays small: a
  /// lease answers the reads itself, and its [mutations] answer the writes.
  DirectoryMutations get mutations;

  /// Releases the lease. Repeated calls succeed.
  void close();
}

/// The reason a directory mutation was refused.
///
/// The lease names the reason in the kind of its failure, and the mount
/// table turns the kind into the Python exception the sandbox reads.
enum DirectoryMutationKind {
  /// The parent of the path names no directory.
  missingParent,

  /// An entry above the path names a file.
  notADirectory,

  /// The path names a directory.
  isDirectory,

  /// The path names no entry.
  missingEntry,

  /// The path names an entry that is already there.
  alreadyExists,

  /// The directory holds entries.
  notEmpty,

  /// The root of the source has no name inside it.
  mountRoot,

  /// The storage of the source would grow past its limit.
  storageLimit,

  /// The destination would lie below the source.
  invalidArgument,

  /// The source lies below a file.
  sourceNotADirectory,
}

/// A refused directory mutation.
///
/// The failure names the reason the lease refused the mutation. The limit
/// of the source is set for a refused capacity and is zero for every other
/// refusal.
@internal
final class DirectoryMutationFailure implements Exception {
  /// Creates the failure of one refused mutation.
  const DirectoryMutationFailure(this.kind, {this.limit = 0});

  /// The reason the mutation was refused.
  final DirectoryMutationKind kind;

  /// The storage limit of the source, for a refused capacity.
  final int limit;

  @override
  String toString() => 'DirectoryMutationFailure($kind, limit: $limit)';
}
