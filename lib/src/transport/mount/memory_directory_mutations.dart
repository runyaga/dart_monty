part of 'directory_capability.dart';

/// Creates the directory at [path] in the memory directory.
///
/// The missing parents of the path are created when [parents] is true, and
/// a directory that is already there is accepted when [existOk] is true. A
/// file that is already there is always refused. The parents that are
/// created stay in the tree when a later component is refused.
// Upstream: crates/monty-fs/src/common.rs:259 at 9ccbaffd.
void _createSourceDirectory(
  _MemoryDirectory directory,
  String path, {
  required bool parents,
  required bool existOk,
}) {
  if (path.isEmpty) {
    // The root of the source is a directory that is already there.
    if (existOk) {
      return;
    }
    throw const DirectoryMutationFailure(DirectoryMutationKind.alreadyExists);
  }
  final name = _lastComponent(path);
  final parent = _existingParent(directory, path);
  if (_acceptExistingDirectory(parent, name, existOk)) {
    return;
  }
  if (parent.missing.isNotEmpty && !parents) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.missingParent);
  }
  var node = parent.node;
  var relative = parent.node.path;
  for (final component in parent.missing) {
    relative = relative.isEmpty ? component : '$relative/$component';
    node = _publishDirectory(directory, node, component, relative);
  }
  relative = relative.isEmpty ? name : '$relative/$name';
  _publishDirectory(directory, node, name, relative);
}

/// Removes the file at [path] from the memory directory.
///
/// The storage of the file is released. A path that names no file and a
/// path that names a directory are refused.
void _removeSourceFile(_MemoryDirectory directory, String path) {
  final parent = _parentNode(directory, path);
  final name = _lastComponent(path);
  final node = parent.children[name];
  if (node == null) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.missingEntry);
  }
  final bytes = node.bytes;
  if (bytes == null) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.isDirectory);
  }
  final removed = _fileStorageBytes(path, bytes.length);
  parent.children.remove(name);
  parent.modifiedSeconds = _nowSeconds();
  directory.storageBytesUsed -= removed;
}

/// Removes the empty directory at [path] from the memory directory.
///
/// The storage of the directory is released. A path that names no
/// directory, a path that names a file and a directory that holds entries
/// are refused.
void _removeSourceDirectory(_MemoryDirectory directory, String path) {
  if (path.isEmpty) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.mountRoot);
  }
  final parent = _parentNode(directory, path);
  final name = _lastComponent(path);
  final node = parent.children[name];
  if (node == null) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.missingEntry);
  }
  if (node.bytes != null) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.notADirectory);
  }
  if (node.children.isNotEmpty) {
    throw const DirectoryMutationFailure(DirectoryMutationKind.notEmpty);
  }
  final removed = _entryStorageBytes(path);
  parent.children.remove(name);
  parent.modifiedSeconds = _nowSeconds();
  directory.storageBytesUsed -= removed;
}

/// Refuses the creation of a directory that is already there.
///
/// A directory is accepted when [existOk] is true, and a file is always
/// refused.
void _refuseExistingDirectory(
  _MemoryDirectoryNode parent,
  String name,
  bool existOk,
) {
  final existing = parent.children[name];
  if (existing == null) {
    return;
  }
  if (existing.bytes == null && existOk) {
    return;
  }
  throw const DirectoryMutationFailure(DirectoryMutationKind.alreadyExists);
}

/// The deepest directory above the last component of [path] that is there,
/// and the components above it that are missing.
///
/// A path whose ancestor names a file is refused.
({
  _MemoryDirectoryNode node,
  List<String> missing,
})
_existingParent(_MemoryDirectory directory, String path) {
  var node = directory.root;
  final missing = <String>[];
  var seenMissing = false;
  final components = path.split('/');
  for (final component in components.take(components.length - 1)) {
    if (seenMissing) {
      missing.add(component);
      continue;
    }
    final child = node.children[component];
    if (child == null) {
      missing.add(component);
      seenMissing = true;
      continue;
    }
    if (child.bytes != null) {
      throw const DirectoryMutationFailure(
        DirectoryMutationKind.notADirectory,
      );
    }
    node = child;
  }

  return (node: node, missing: missing);
}

/// Creates the directory [name] below [parent] and returns its node.
///
/// The directory takes its own storage of the source. The storage is
/// checked before the directory is published, so a refused creation
/// leaves the source as it was.
_MemoryDirectoryNode _publishDirectory(
  _MemoryDirectory directory,
  _MemoryDirectoryNode parent,
  String name,
  String path,
) {
  final used = directory.storageBytesUsed;
  final added = _entryStorageBytes(path);
  _checkSourceStorage(used, 0, added, directory.storageBytesLimit);
  final node = _MemoryDirectoryNode(path);
  parent.children[name] = node;
  final now = _nowSeconds();
  node.modifiedSeconds = now;
  parent.modifiedSeconds = now;
  directory.storageBytesUsed = used + added;

  return node;
}

/// The name of the entry at [path].
String _lastComponent(String path) => path.substring(path.lastIndexOf('/') + 1);

/// An accepted existing directory keeps its children and storage charge.
bool _acceptExistingDirectory(
  ({_MemoryDirectoryNode node, List<String> missing}) parent,
  String name,
  bool existOk,
) {
  if (parent.missing.isNotEmpty) return false;
  _refuseExistingDirectory(parent.node, name, existOk);

  return parent.node.children.containsKey(name);
}
