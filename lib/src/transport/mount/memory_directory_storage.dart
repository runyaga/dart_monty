part of 'directory_capability.dart';

/// The largest integer every compiler represents exactly.
///
/// A build that compiles to JavaScript keeps integers as doubles, and a
/// double holds every integer up to two to the fifty-third power exactly.
const int _maxExactInteger = 9007199254740992;

/// The logical storage one directory entry costs.
///
/// Every entry costs 256 bytes plus the UTF-8 byte length of its canonical
/// relative path.
int _entryStorageBytes(String path) => _utf8Length(path) + 256;

/// The logical storage one file costs.
///
/// A file costs its entry charge plus the bytes it holds.
int _fileStorageBytes(String path, int length) =>
    _entryStorageBytes(path) + length;

/// Refuses a storage limit that no build can hold exactly.
void _checkStorageLimit(int limit) {
  if (limit < 0) {
    throw RangeError.range(
      limit,
      0,
      null,
      'storageBytesLimit',
      'must not be negative',
    );
  }
  if (limit > _maxExactInteger) {
    throw RangeError.range(
      limit,
      0,
      _maxExactInteger,
      'storageBytesLimit',
      'must be at most two to the fifty-third power',
    );
  }
}

/// Adds two storage charges without leaving the exactly representable range.
int _addExact(int left, int right) {
  if (left > _maxExactInteger - right) {
    throw RangeError(
      'the storage charge is larger than two to the fifty-third power',
    );
  }

  return left + right;
}

/// The number of UTF-8 bytes a string holds.
int _utf8Length(String value) => utf8.encode(value).length;

/// Refuses a mutation that would grow the storage of a source past its
/// limit.
///
/// The current total loses the charge of the entry the mutation replaces and
/// gains the charge of the entry it publishes. A refused mutation publishes
/// nothing and spends none of the storage.
void _checkSourceStorage(
  int current,
  int removed,
  int added,
  int limit,
) {
  final projected = _addExact(current - removed, added);
  if (projected > limit) {
    throw DirectoryMutationFailure(
      DirectoryMutationKind.storageLimit,
      limit: limit,
    );
  }
}

/// The storage the subtree of [node] takes at the paths it holds now.
///
/// Every entry is charged its path, and a file its bytes as well.
int _subtreeStorageBytes(_MemoryDirectoryNode node) {
  final bytes = node.bytes;
  var total = bytes == null
      ? _entryStorageBytes(node.path)
      : _fileStorageBytes(node.path, bytes.length);
  for (final child in node.children.values) {
    total = _addExact(total, _subtreeStorageBytes(child));
  }

  return total;
}

/// The storage the subtree of [node] takes at the paths it holds after the
/// move from [source] to [destination].
///
/// The path of every entry below the source grows with the move, so the
/// charge of the subtree is computed at the paths it takes after it.
int _movedSubtreeStorageBytes(
  _MemoryDirectoryNode node,
  String source,
  String destination,
) {
  final bytes = node.bytes;
  final path = _movedPath(node.path, source, destination);
  var total = bytes == null
      ? _entryStorageBytes(path)
      : _fileStorageBytes(path, bytes.length);
  for (final child in node.children.values) {
    total = _addExact(
      total,
      _movedSubtreeStorageBytes(child, source, destination),
    );
  }

  return total;
}

/// The path the entry at [path] takes after the move.
///
/// The root of the moved subtree takes the destination, and every entry below
/// it keeps its name below the new root.
String _movedPath(String path, String source, String destination) =>
    '$destination${path.substring(source.length)}';
