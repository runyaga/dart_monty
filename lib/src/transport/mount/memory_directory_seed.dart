part of 'directory_capability.dart';

/// Validates every seed path and returns it unchanged.
///
/// A seed path is relative to the root directory, and the root directory is
/// the empty path. A path carries no empty, "." or ".." component, no NUL, no
/// trailing slash and no unpaired surrogate. The spelling of a valid path is
/// preserved exactly.
String _validateDirectoryPath(String path, {required bool rootAllowed}) {
  if (path.isEmpty) {
    if (rootAllowed) {
      return path;
    }

    throw ArgumentError.value(path, 'path', 'must not be empty');
  }
  _validatePathShape(path);
  _validatePathComponents(path);

  return path;
}

/// Rejects a path that is absolute, ends with a separator or holds a NUL or
/// an unpaired surrogate.
void _validatePathShape(String path) {
  if (path.startsWith('/')) {
    throw ArgumentError.value(path, 'path', 'must be relative');
  }
  if (path.endsWith('/')) {
    throw ArgumentError.value(path, 'path', 'must not end with a separator');
  }
  if (path.contains('\u0000')) {
    throw ArgumentError.value(path, 'path', 'must not contain NUL');
  }
  if (_hasUnpairedSurrogate(path)) {
    throw ArgumentError.value(
      path,
      'path',
      'must not contain an unpaired surrogate',
    );
  }
}

/// Rejects a path with an empty, "." or ".." component.
void _validatePathComponents(String path) {
  for (final component in path.split('/')) {
    if (component.isEmpty) {
      throw ArgumentError.value(
        path,
        'path',
        'must not contain an empty component',
      );
    }
    if (component == '.' || component == '..') {
      throw ArgumentError.value(
        path,
        'path',
        'must not contain a "$component" component',
      );
    }
  }
}

/// Validates the paths of a seed's files and directories.
void _validateSeedPaths(Map<String, List<int>> files, Set<String> directories) {
  for (final path in files.keys) {
    _validateDirectoryPath(path, rootAllowed: false);
  }
  for (final path in directories) {
    _validateDirectoryPath(path, rootAllowed: true);
  }
}

/// Whether the string holds a surrogate that pairs with nothing.
bool _hasUnpairedSurrogate(String value) {
  var afterHighSurrogate = false;
  for (final unit in value.codeUnits) {
    if (afterHighSurrogate) {
      if (unit < 0xDC00 || unit > 0xDFFF) {
        return true;
      }
      afterHighSurrogate = false;
      continue;
    }
    if (unit >= 0xD800 && unit <= 0xDBFF) {
      afterHighSurrogate = true;
      continue;
    }
    if (unit >= 0xDC00 && unit <= 0xDFFF) {
      return true;
    }
  }

  return afterHighSurrogate;
}

/// Builds the memory directory described by a seed.
///
/// The whole seed is validated before the tree is published: the paths are
/// relative, the bytes lie between 0 and 255, no path names a file and a
/// directory, and no entry sits below a file. The projected storage is
/// checked against the limit before the file bytes are copied. The tree holds
/// the implicit parent directories of every entry, keeps the empty
/// directories, and counts a shared parent once.
_MemoryDirectory _seedDirectory(
  Map<String, List<int>> files,
  Set<String> directories,
  int storageBytesLimit,
) {
  _checkStorageLimit(storageBytesLimit);
  _validateSeedPaths(files, directories);
  final fileLengths = _validateSeedBytes(files);
  _rejectConflictingPaths(files, directories);
  final used = _chargeSeedStorage(fileLengths, directories, storageBytesLimit);

  return _MemoryDirectory(
    _buildTree(files, directories),
    storageBytesLimit,
    used,
  );
}

/// Validates every seed byte and returns the length of each file's bytes.
Map<String, int> _validateSeedBytes(Map<String, List<int>> files) {
  final lengths = <String, int>{};
  for (final entry in files.entries) {
    for (final byte in entry.value) {
      if (byte < 0 || byte > 255) {
        throw RangeError.value(
          byte,
          'files["${entry.key}"]',
          'byte values must be between 0 and 255',
        );
      }
    }
    lengths[entry.key] = entry.value.length;
  }

  return lengths;
}

/// Charges the storage of a seed's files and directories.
///
/// Every file is charged its bytes and its path, and every directory its
/// path, once. The directories the seed does not name are charged as well:
/// a file creates them. The charge is the total the directory holds.
int _chargeSeedStorage(
  Map<String, int> fileLengths,
  Set<String> directories,
  int storageBytesLimit,
) {
  final paths = <String>{};
  var charge = 0;

  void addCharge(int bytes) {
    charge = _addExact(charge, bytes);
    if (charge > storageBytesLimit) {
      throw RangeError(
        'the seed storage of $charge bytes is larger than the storage limit '
        'of $storageBytesLimit bytes',
      );
    }
  }

  void addDirectory(String path) {
    if (path.isNotEmpty && paths.add(path)) {
      addCharge(_entryStorageBytes(path));
    }
  }

  for (final entry in fileLengths.entries) {
    addCharge(_fileStorageBytes(entry.key, entry.value));
  }
  for (final path in directories) {
    addDirectory(path);
    _ancestorPaths(path).forEach(addDirectory);
  }
  for (final path in fileLengths.keys) {
    _ancestorPaths(path).forEach(addDirectory);
  }

  return charge;
}

/// Rejects a seed that names one path twice or places an entry below a file.
void _rejectConflictingPaths(
  Map<String, List<int>> files,
  Set<String> directories,
) {
  for (final path in directories) {
    if (files.containsKey(path)) {
      throw ArgumentError.value(
        path,
        'directories',
        'names both a file and a directory',
      );
    }
  }
  final trie = SeedPathTrie(files.keys);
  for (final path in files.keys) {
    _rejectFileAncestor(path, trie);
  }
  for (final path in directories) {
    _rejectFileAncestor(path, trie);
  }
}

/// Rejects an entry that sits below a file of the same seed.
void _rejectFileAncestor(String path, SeedPathTrie trie) {
  final ancestor = trie.fileAncestor(path);
  if (ancestor != null) {
    throw ArgumentError.value(
      path,
      'files',
      'places a descendant beneath the file "$ancestor"',
    );
  }
}

/// Holds file markers indexed by path component.

/// The paths above a path, the root directory excluded.
Iterable<String> _ancestorPaths(String path) sync* {
  var index = path.indexOf('/');
  while (index >= 0) {
    yield path.substring(0, index);
    index = path.indexOf('/', index + 1);
  }
}

/// Builds the tree of a validated seed.
///
/// The directories the seed names come first, in the order it names them,
/// and the files after them, in the order it names them. A file creates the
/// directories above it that the seed does not name, so the tree holds its
/// entries in the order a host would have created them.
_MemoryDirectoryNode _buildTree(
  Map<String, List<int>> files,
  Set<String> directories,
) {
  final root = _MemoryDirectoryNode('');
  for (final path in directories) {
    _insertPath(root, path);
  }
  for (final entry in files.entries) {
    _insertPath(root, entry.key).bytes = Uint8List.fromList(entry.value);
  }

  return root;
}

/// Inserts a path into the tree and returns the node it names.
_MemoryDirectoryNode _insertPath(_MemoryDirectoryNode root, String path) {
  var node = root;
  var prefix = '';
  for (final component in path.split('/')) {
    prefix = prefix.isEmpty ? component : '$prefix/$component';
    final existing = node.children[component];
    if (existing == null) {
      final created = _MemoryDirectoryNode(prefix);
      node.children[component] = created;
      node = created;
    } else {
      node = existing;
    }
  }

  return node;
}
