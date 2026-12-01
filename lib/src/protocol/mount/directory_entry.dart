/// Immutable metadata of one entry of an in-memory directory.
library;

import 'package:meta/meta.dart';

/// The metadata of one entry of a directory source.
///
/// The metadata describes the entry's kind, its content length and the time
/// of its last change. A directory holds no content bytes.
@internal
final class DirectoryEntry {
  /// Creates the metadata of one entry.
  const DirectoryEntry({
    required this.isDirectory,
    required this.byteLength,
    required this.modifiedSeconds,
  });

  /// Whether the entry is a directory.
  final bool isDirectory;

  /// The content bytes a file holds, or zero for a directory.
  final int byteLength;

  /// The epoch seconds of the entry's last change.
  final double modifiedSeconds;
}
