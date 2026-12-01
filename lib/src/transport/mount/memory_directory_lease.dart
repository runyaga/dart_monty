part of 'directory_capability.dart';

/// A lease that retains one memory directory.
final class _MemoryDirectoryLease
    implements DirectoryLease, DirectoryMutations {
  _MemoryDirectoryLease(this._directory);

  _MemoryDirectory? _directory;

  @override
  DirectoryTree snapshot() {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }

    return _snapshotDirectory(retained);
  }

  @override
  DirectoryEntry? lookup(String path) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    final node = _nodeAt(retained, path);
    if (node == null) {
      return null;
    }

    return _entryOf(node);
  }

  @override
  Iterable<String> childNames(String path) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    final node = _nodeAt(retained, path);
    if (node == null) {
      return const [];
    }

    return node.children.keys;
  }

  @override
  Uint8List readFile(String path, {required int bytesLimit}) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    final node = _nodeAt(retained, path);
    final bytes = node?.bytes;
    if (bytes == null) {
      throw StateError('no file at $path');
    }
    if (bytes.length > bytesLimit) {
      throw StateError('the file at $path is longer than $bytesLimit bytes');
    }

    return Uint8List.fromList(bytes);
  }

  @override
  void replaceFile(String path, List<int> bytes) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    final parent = _parentNode(retained, path);
    final existing = parent.children[_lastComponent(path)];
    final oldBytes = existing?.bytes;
    if (existing != null && oldBytes == null) {
      throw const DirectoryMutationFailure(DirectoryMutationKind.isDirectory);
    }
    final used = retained.storageBytesUsed;
    final removed = oldBytes == null
        ? 0
        : _fileStorageBytes(path, oldBytes.length);
    final added = _fileStorageBytes(path, bytes.length);
    _checkSourceStorage(
      used,
      removed,
      added,
      retained.storageBytesLimit,
    );
    final node = existing ?? _MemoryDirectoryNode(path);
    if (existing == null) {
      parent.children[_lastComponent(path)] = node;
    }
    node.bytes = Uint8List.fromList(bytes);
    final now = _nowSeconds();
    node.modifiedSeconds = now;
    parent.modifiedSeconds = now;
    retained.storageBytesUsed = used - removed + added;
  }

  @override
  void createDirectory(
    String path, {
    required bool parents,
    required bool existOk,
  }) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    _createSourceDirectory(retained, path, parents: parents, existOk: existOk);
  }

  @override
  void removeFile(String path) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    _removeSourceFile(retained, path);
  }

  @override
  void removeDirectory(String path) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    _removeSourceDirectory(retained, path);
  }

  @override
  void rename(String source, String destination) {
    final retained = _directory;
    if (retained == null) {
      throw StateError('the directory lease is closed');
    }
    _renameSourceEntry(retained, source, destination);
  }

  @override
  DirectoryMutations get mutations => this;

  @override
  void close() {
    _directory = null;
  }

  /// The node at [path], or null when the tree holds no entry there.
  _MemoryDirectoryNode? _nodeAt(_MemoryDirectory directory, String path) =>
      _nodeAtPath(directory, path);

  /// The metadata of one node, or null when the node holds no bytes and no
  /// children, which no valid tree produces.
  DirectoryEntry? _entryOf(_MemoryDirectoryNode node) {
    final bytes = node.bytes;
    if (bytes != null) {
      return DirectoryEntry(
        isDirectory: false,
        byteLength: bytes.length,
        modifiedSeconds: node.modifiedSeconds,
      );
    }

    return DirectoryEntry(
      isDirectory: true,
      byteLength: 0,
      modifiedSeconds: node.modifiedSeconds,
    );
  }
}

/// The node at [path], or null when the tree holds no entry there.
_MemoryDirectoryNode? _nodeAtPath(_MemoryDirectory directory, String path) {
  var node = directory.root;
  if (path.isEmpty) {
    return node;
  }
  for (final component in path.split('/')) {
    final child = node.children[component];
    if (child == null) {
      return null;
    }
    node = child;
  }

  return node;
}

/// The node of the directory that holds [path].
///
/// A path that names no parent, a path whose parent names no directory and
/// a path below a file are refused.
_MemoryDirectoryNode _parentNode(_MemoryDirectory directory, String path) {
  if (path.isEmpty) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.isDirectory);
  }
  final components = path.split('/')..removeLast();
  var node = directory.root;
  for (final component in components) {
    final child = node.children[component];
    if (child == null) {
      throw const DirectoryMutationFailure(DirectoryMutationKind.missingParent);
    }
    if (child.bytes != null) {
      throw const DirectoryMutationFailure(
        DirectoryMutationKind.notADirectory,
      );
    }
    node = child;
  }

  return node;
}

/// Renames the entry at [source] to [destination] in the memory directory.
///
/// The moved subtree keeps its bytes and its children, and every entry below
/// it takes the path it holds after the move. The storage of the source is
/// checked before the new nodes are published, so a refused rename leaves the
/// tree as it was.
void _renameSourceEntry(
  _MemoryDirectory directory,
  String source,
  String destination,
) {
  if (source.isEmpty || destination.isEmpty) {
    // The root of the source has no name inside it.
    throw const DirectoryMutationFailure(DirectoryMutationKind.mountRoot);
  }
  // The parent of the destination comes first, as the pinned backends check
  // it before the source.
  final destinationParent = _parentNode(directory, destination);
  final node = _sourceNode(directory, source);
  if (node == null) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.missingEntry);
  }
  if (source == destination) {
    // The entry keeps its place, its bytes and its time.
    return;
  }
  final sourceIsDirectory = node.bytes == null;
  final existing = destinationParent.children[_lastComponent(destination)];
  if (existing != null) {
    _refuseRenameTarget(node, existing);
  }
  if (sourceIsDirectory && destination.startsWith('$source/')) {
    // A directory cannot be moved below itself.
    throw const DirectoryMutationFailure(
      DirectoryMutationKind.invalidArgument,
    );
  }
  _publishRename(directory, node, source, destination, existing);
}

/// The node at [source], or null when the tree holds no entry there.
///
/// A path below a file names no entry, and the host reports such a path as a
/// path below a file, not as a missing one.
_MemoryDirectoryNode? _sourceNode(
  _MemoryDirectory directory,
  String source,
) {
  final components = source.split('/');
  var node = directory.root;
  for (var index = 0; index < components.length; index++) {
    final child = node.children[components[index]];
    if (child == null) {
      return null;
    }
    if (child.bytes != null && index < components.length - 1) {
      throw const DirectoryMutationFailure(
        DirectoryMutationKind.sourceNotADirectory,
      );
    }
    node = child;
  }

  return node;
}

/// Refuses a destination that does not take the kind of the source.
///
/// A file may not take the place of a directory, a directory may not take
/// the place of a file, and a directory that holds entries may not be
/// replaced.
void _refuseRenameTarget(
  _MemoryDirectoryNode source,
  _MemoryDirectoryNode destination,
) {
  final sourceIsDirectory = source.bytes == null;
  final destinationIsDirectory = destination.bytes == null;
  if (sourceIsDirectory && !destinationIsDirectory) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.notADirectory);
  }
  if (!sourceIsDirectory && destinationIsDirectory) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.isDirectory);
  }
  if (destinationIsDirectory && destination.children.isNotEmpty) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.notEmpty);
  }
}

/// Publishes the move of the subtree at [source] to [destination].
///
/// The storage of the source is checked before the new nodes are published,
/// so a refused move leaves the tree and its total as they were. The moved
/// entries carry the time of the move, and the directories that hold them
/// carry it as well.
void _publishRename(
  _MemoryDirectory directory,
  _MemoryDirectoryNode node,
  String source,
  String destination,
  _MemoryDirectoryNode? existing,
) {
  final removed =
      _subtreeStorageBytes(node) +
      (existing == null ? 0 : _subtreeStorageBytes(existing));
  final added = _movedSubtreeStorageBytes(node, source, destination);
  _checkSourceStorage(
    directory.storageBytesUsed,
    removed,
    added,
    directory.storageBytesLimit,
  );

  final now = _nowSeconds();
  final replacement = _replacementNode(node, source, destination, now);
  final sourceParent = _parentNode(directory, source);
  final destinationParent = _parentNode(directory, destination);
  sourceParent.children.remove(_lastComponent(source));
  destinationParent.children[_lastComponent(destination)] = replacement;
  directory.storageBytesUsed = _addExact(
    directory.storageBytesUsed - removed,
    added,
  );
  sourceParent.modifiedSeconds = now;
  if (!identical(sourceParent, destinationParent)) {
    destinationParent.modifiedSeconds = now;
  }
}

/// Builds the node that replaces [node] after the move.
///
/// The path of a node is final, so the subtree below the source is rebuilt
/// with the paths it takes after the move.
// Divergence: C-15: A moved entry carries the time of the move, where the pinned backends keep the time of the moved entry (upstream crates/monty-fs/src/overlay.rs:1392 at 1.3.0)
_MemoryDirectoryNode _replacementNode(
  _MemoryDirectoryNode node,
  String source,
  String destination,
  double now,
) {
  final replacement = _MemoryDirectoryNode(
    _movedPath(node.path, source, destination),
  )..modifiedSeconds = now;
  final bytes = node.bytes;
  if (bytes != null) {
    replacement.bytes = bytes;

    return replacement;
  }
  for (final child in node.children.values) {
    replacement.children[_lastComponent(child.path)] = _replacementNode(
      child,
      source,
      destination,
      now,
    );
  }

  return replacement;
}
