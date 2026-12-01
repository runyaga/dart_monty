part of 'directory_capability.dart';

/// The contents of one memory directory.
final class _MemoryDirectory {
  _MemoryDirectory(this.root, this.storageBytesLimit, this.storageBytesUsed);

  final _MemoryDirectoryNode root;

  /// The bytes the directory may hold.
  final int storageBytesLimit;

  /// The bytes the directory holds.
  int storageBytesUsed;
}

/// Collects the files and directories a memory directory holds.
///
/// The paths are canonical root-relative paths, and the root directory is
/// the empty path. Every directory is collected, the empty ones included.
/// The snapshot copies every byte buffer, so the collected tree and the
/// published snapshot share no storage. The tree is not changed, so a
/// snapshot that fails leaves the source as it was.
DirectoryTree _snapshotDirectory(_MemoryDirectory directory) {
  final files = <String, List<int>>{};
  final directories = <String>{};
  _collectDirectory(directory.root, files, directories);

  return DirectoryTree(files: files, directories: directories);
}

/// Collects the entries below one node of a memory directory tree.
void _collectDirectory(
  _MemoryDirectoryNode node,
  Map<String, List<int>> files,
  Set<String> directories,
) {
  for (final child in node.children.values) {
    final bytes = child.bytes;
    if (bytes != null) {
      files[child.path] = bytes;
      continue;
    }
    directories.add(child.path);
    _collectDirectory(child, files, directories);
  }
}
