/// An immutable copy of a directory tree's files and directories.
///
/// The tree copies every supplied byte buffer, so a later change to the
/// caller's collections cannot change it. The published collections and byte
/// views reject writes, and the root directory is always present.
library;

import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

/// The files and directories in this tree.
///
/// Trees returned by `DirectorySource` have canonical root-relative paths.
/// This constructor preserves supplied paths. The empty path represents the
/// root. Trees with the same files and directories are equal.
@immutable
final class DirectoryTree {
  /// Creates a tree from copies of [files] and [directories].
  ///
  /// Every byte buffer is copied, the root directory is added when it is
  /// absent, and the published collections reject writes.
  DirectoryTree({
    Map<String, List<int>> files = const {},
    Set<String> directories = const {},
  }) : _files = UnmodifiableMapView({
         for (final MapEntry(key: path, value: bytes) in files.entries)
           path: Uint8List.fromList(bytes).asUnmodifiableView(),
       }),
       _directories = UnmodifiableSetView({...directories, ''});

  final Map<String, Uint8List> _files;

  final Set<String> _directories;

  /// Compares byte buffers by their contents.
  static const ListEquality<int> _byteEquality = ListEquality<int>();

  /// The files in this tree, keyed by their path.
  Map<String, Uint8List> get files => _files;

  /// The directories in this tree, including the root directory.
  Set<String> get directories => _directories;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! DirectoryTree) {
      return false;
    }
    if (other._files.length != _files.length) {
      return false;
    }
    for (final MapEntry(key: path, value: bytes) in _files.entries) {
      final otherBytes = other._files[path];
      if (otherBytes == null || !_byteEquality.equals(bytes, otherBytes)) {
        return false;
      }
    }
    if (other._directories.length != _directories.length) {
      return false;
    }

    return other._directories.containsAll(_directories);
  }

  @override
  int get hashCode => _contentHash();

  @override
  String toString() =>
      'DirectoryTree(files: ${_files.length}, directories: '
      '${_directories.length})';

  /// A hash of this tree's contents, independent of the map's order.
  int _contentHash() {
    var fileHash = 0;
    final paths = _files.keys.toList()..sort();
    for (final path in paths) {
      fileHash =
          (fileHash + Object.hash(path, Object.hashAll(_files[path]!))) &
          0x7fffffff;
    }
    var directoryHash = 0;
    final names = _directories.toList()..sort();
    for (final name in names) {
      directoryHash = (directoryHash + name.hashCode) & 0x7fffffff;
    }

    return Object.hash(fileHash, directoryHash);
  }
}
