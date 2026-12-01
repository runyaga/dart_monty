part of 'source_mount_table.dart';

/// The bytes one listing entry costs the mount's memory budget.
///
/// The pinned reader charges every entry of a listing this much, beside the
/// length of its name and the length of the path it returns.
const int _listingEntryMemoryUsage = 128;

/// The operations that list the entries of a directory.
const Set<pb.OsCall_Call> _listingOperations = {
  pb.OsCall_Call.iterdir,
};

/// The operations that read a subtree of the mounts.
const Set<pb.OsCall_Call> _scanOperations = {
  pb.OsCall_Call.scan,
};

/// Answers a listing call from the children of the directory it names.
///
/// A path no mount covers is declined, so the fallback serves it.
Uint8List? _answerListing(
  List<_SourceMount> mounts,
  pb.OsCall call,
  _SourceRequest request,
) {
  final normalized = normalizeVirtualPath(request.path);
  final mount = _mountFor(mounts, normalized);
  if (mount == null) {
    return null;
  }
  final relative = _relativeMountPath(normalized, mount.virtualPath);
  final entry = _overlayVisibleEntry(mount, relative);
  if (entry == null) {
    return _failureReply(
      call.callId,
      _absentFailure(mount, relative, normalized),
      existence: false,
    );
  }
  if (!entry.isDirectory) {
    return _failureReply(
      call.callId,
      _notADirectory(normalized),
      existence: false,
    );
  }
  final paths = _listedPaths(mount, relative, normalized);
  if (paths == null) {
    return _failureReply(
      call.callId,
      _memoryFailure(mount.binding.configuration.memoryUsageLimit),
      existence: false,
    );
  }

  return _valueReply(
    call.callId,
    MontyList([for (final path in paths) MontyString(path)]),
  );
}

/// The virtual paths of the children of the directory at [relative], or null
/// when the listing exceeds the mount's budget.
///
/// The budget pays for the listing twice. The first phase reads the entries
/// and may spend half of the budget, the second returns their paths and
/// spends the whole of it. The names are read twice, and the tree is not
/// copied: the listing walks the children of the directory as they are.
///
/// The entries of the overlay come first and are paid for twice over, as
/// the pinned reader pays for the set that holds their names. The children
/// of the source follow, and the ones the overlay hides are not listed.
// Upstream: crates/monty-fs/src/overlay.rs:1121 at 9ccbaffd.
List<String>? _listedPaths(
  _SourceMount mount,
  String relative,
  String parent,
) {
  final budget = _availableMemory(mount);
  final children = _overlayChildren(mount, relative, includeSource: false);
  final overlay = _overlayListing(children, parent, budget);
  if (overlay == null) {
    return null;
  }
  final left = budget - overlay.usage;
  final source = _sourceListing(mount, relative, (parent, left));

  return source == null ? null : [...overlay.paths, ...source.paths];
}

/// The paths of the children the overlay holds, and the memory they cost.
///
/// The name of an entry of the overlay is held twice: once by the set that
/// keeps the names apart and once by the listing itself.
({List<String> paths, int usage})? _overlayListing(
  Iterable<_OverlayChild> children,
  String parent,
  int available,
) {
  var usage = 0;
  final paths = <String>[];
  for (final child in children) {
    if (child.entry == null) {
      continue;
    }
    usage += _textBytes(child.name) * 2 + _listingEntryMemoryUsage;
    if (usage > available) {
      return null;
    }
    if (_overlayHidden(child)) {
      continue;
    }
    final path = _childPath(parent, child.name);
    usage += _textBytes(path) + _listingEntryMemoryUsage;
    if (usage > available) {
      return null;
    }
    paths.add(path);
  }

  return (paths: paths, usage: usage);
}

/// The paths of the children the source holds, and the memory they cost.
///
/// The names are read first and may spend half of what is left of the
/// budget, and the paths of the children follow.
({List<String> paths, int usage})? _sourceListing(
  _SourceMount mount,
  String relative,
  (String, int) budget,
) {
  final (parent, available) = budget;
  final names = _sourceNames(mount, relative, available ~/ 2);
  if (names == null) return null;
  var usage = names.fold(
    0,
    (sum, name) => sum + _textBytes(name) + _listingEntryMemoryUsage,
  );
  final paths = <String>[];
  for (final name in names) {
    if (mount.overlay[_join(relative, name)] != null) continue;
    final path = _childPath(parent, name);
    usage += _textBytes(path) + _listingEntryMemoryUsage;
    if (usage > available) {
      return null;
    }
    paths.add(path);
  }

  return (paths: paths, usage: usage);
}

/// The virtual path of the child [name] of the directory at [parent].
///
/// A parent that ends with a separator keeps it, so the root mount's
/// children are named below the root.
String _childPath(String parent, String name) =>
    parent.endsWith('/') ? '$parent$name' : '$parent/$name';

/// The length of [text] in bytes.
///
/// The budget is charged in bytes, as the pinned reader charges it.
int _textBytes(String text) => utf8.encode(text).length;

/// Scan listings charge overlay names and source names before deduplication.
// Upstream: crates/monty-fs/src/overlay.rs:431 at 9ccbaffd.
List<String>? _boundedChildren(
  _SourceMount mount,
  String relative,
  int available,
) {
  var usage = 0;
  final names = <String>[];
  for (final child in _overlayChildren(mount, relative)) {
    usage +=
        _listingEntryMemoryUsage +
        _textBytes(child.name) * (child.entry == null ? 1 : 2);
    if (usage > available) return null;
    if (_overlayHidden(child)) {
      continue;
    }
    if (child.entry == null &&
        mount.overlay[_join(relative, child.name)] != null) {
      continue;
    }
    names.add(child.name);
  }

  return names;
}

/// Source listing names are admitted before allocation and deduplication.
List<String>? _sourceNames(_SourceMount mount, String relative, int budget) {
  final children = mount.overlay[relative] is _OverlayDirectory
      ? const <String>[]
      : mount.lease.childNames(relative);
  final names = <String>[];
  var usage = 0;
  for (final name in children) {
    usage += _textBytes(name) + _listingEntryMemoryUsage;
    if (usage > budget) return null;
    names.add(name);
  }

  return names;
}
