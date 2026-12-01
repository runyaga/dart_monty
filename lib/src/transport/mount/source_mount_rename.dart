part of 'source_mount_table.dart';

/// Answers a rename whose two sides name one mount.
///
/// The two sides are bound once. A rename whose sides name one mount is
/// answered by that mount, a rename whose sides name two mounts is refused,
/// and a rename no mount covers is declined, so the fallback answers it.
Uint8List? _answerRename(
  List<_SourceMount> mounts,
  pb.OsCall call,
  _SourceRequest request,
) {
  final destination = request.destination;
  if (destination == null) {
    // No source operation is answered yet: the call reaches the host's
    // OS handler.
    return null;
  }
  final sides = _renameSides(mounts, request.path, destination);
  final source = sides.source;
  if (source == null && sides.target == null) {
    // Neither side is mounted: the call belongs to the fallback.
    return null;
  }
  if (source != null && identical(source, sides.target)) {
    // Both sides name one mount: the mount renames the entry.
    return _renameWithinMount(source, call, request, destination);
  }

  return _failureReply(
    call.callId,
    _crossMountFailure(request.path, destination),
    existence: false,
  );
}

/// The failure of a rename whose two sides name different mounts.
///
/// The message names the two paths as they were sent.
MountFailure _crossMountFailure(String source, String destination) =>
    MountFailure(
      excType: 'OSError',
      message:
          '[Errno 18] Invalid cross-device link: ${pythonRepr(source)} -> '
          '${pythonRepr(destination)}',
      attributes: {
        'errno': const MontyInt(18),
        'strerror': const MontyString('Invalid cross-device link'),
        'src': MontyString(source),
        'dst': MontyString(destination),
      },
    );

/// Answers a rename whose two sides name one mount.
///
/// The read-only gate comes first, as the pinned reader refuses a mutation
/// before the backend sees the call. The root of the mount has no name
/// inside it, so it is never renamed. A mount in overlay mode answers the
/// call from its overlay and leaves the source as it is.
Uint8List? _renameWithinMount(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String destination,
) {
  final mode = mount.binding.configuration.mode;
  if (mode == 'read-only') {
    return _failureReply(
      call.callId,
      _readOnlyFailure(request.path),
      existence: false,
    );
  }
  if (mode == 'overlay') {
    return _renameOverlay(mount, call, request, destination);
  }

  return _renameSource(mount, call, request, destination);
}

/// Renames the entry the call names in the source of the mount.
///
/// The root of the mount is refused on both sides. The lease moves the entry
/// and the entries below it, and a refusal names the side that caused it.
Uint8List? _renameSource(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String destination,
) {
  final source = normalizeVirtualPath(request.path);
  final target = normalizeVirtualPath(destination);
  final sourceRelative = _relativeMountPath(source, mount.virtualPath);
  final destinationRelative = _relativeMountPath(target, mount.virtualPath);
  if (sourceRelative.isEmpty) {
    return _failureReply(
      call.callId,
      _mountRootFailure(request.path),
      existence: false,
    );
  }
  if (destinationRelative.isEmpty) {
    return _failureReply(
      call.callId,
      _mountRootFailure(destination),
      existence: false,
    );
  }
  try {
    mount.lease.mutations.rename(sourceRelative, destinationRelative);
  } on DirectoryMutationFailure catch (failure) {
    return _failureReply(
      call.callId,
      _renameFailure(failure, request, destination),
      existence: false,
    );
  }

  return _valueReply(call.callId, const MontyNone());
}

/// The failure of a rename the source refused.
///
/// A refusal of the source names the source, and a refusal of the
/// destination names the destination.
// Divergence: C-14: A refusal of the destination names the destination, as the pinned overlay backend does, where the pinned direct backend names the source (upstream crates/monty-fs/src/direct.rs:208 at 1.3.0)
MountFailure _renameFailure(
  DirectoryMutationFailure failure,
  _SourceRequest request,
  String destination,
) {
  final source = request.path;

  return switch (failure.kind) {
    DirectoryMutationKind.missingEntry => _missingFile(source),
    DirectoryMutationKind.missingParent => _missingFile(destination),
    DirectoryMutationKind.notADirectory => _notADirectory(destination),
    DirectoryMutationKind.sourceNotADirectory => _notADirectory(source),
    DirectoryMutationKind.isDirectory => _isADirectory(destination),
    DirectoryMutationKind.notEmpty => _notEmpty(destination),
    DirectoryMutationKind.alreadyExists => _alreadyExists(destination),
    DirectoryMutationKind.mountRoot => _mountRootFailure(source),
    DirectoryMutationKind.invalidArgument => _invalidArgument(source),
    DirectoryMutationKind.storageLimit => _storageFailure(failure.limit),
  };
}

/// The failure of a rename that would move a directory into itself.
MountFailure _invalidArgument(String path) => MountFailure(
  excType: 'OSError',
  message: "Invalid argument: '$path'",
  attributes: {
    'errno': const MontyInt(22),
    'strerror': const MontyString('Invalid argument'),
    'filename': MontyString(path),
  },
);

/// Answers a rename in the overlay of the mount.
///
/// The overlay answers the call: the source of the mount keeps its file, and
/// the entries the feed sees move with the rename. The order of the checks
/// is the order of the pinned overlay backend.
Uint8List? _renameOverlay(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String destination,
) {
  final source = normalizeVirtualPath(request.path);
  final target = normalizeVirtualPath(destination);
  final sourceRelative = _relativeMountPath(source, mount.virtualPath);
  final destinationRelative = _relativeMountPath(target, mount.virtualPath);
  final root = _overlayRootFailure(
    sourceRelative,
    destinationRelative,
    request.path,
    destination,
  );
  if (root != null) {
    return _failureReply(call.callId, root, existence: false);
  }
  final refusal = _overlayRenameRefusal(
    mount,
    sourceRelative,
    destinationRelative,
    request.path,
    destination,
  );
  if (refusal != null) {
    return _failureReply(call.callId, refusal, existence: false);
  }
  final failure = _overlayRename(
    mount,
    sourceRelative,
    destinationRelative,
    request.path,
  );
  if (failure != null) {
    return _failureReply(call.callId, failure, existence: false);
  }

  return _valueReply(call.callId, const MontyNone());
}

/// The failure of a rename of the root of the mount, or null.
///
/// The root of the mount has no name inside it, so it is never renamed.
MountFailure? _overlayRootFailure(
  String source,
  String destination,
  String sourcePath,
  String destinationPath,
) {
  if (source.isEmpty) {
    return _mountRootFailure(sourcePath);
  }
  if (destination.isEmpty) {
    return _mountRootFailure(destinationPath);
  }

  return null;
}

/// The failure of a rename the overlay refuses, or null when it may go on.
///
/// The parents of the destination come first, then the parents of the
/// source, the source itself, the kind of the destination, the entries of
/// the destination and the move below the source. A refusal of the
/// destination names the destination, and a refusal of the source names the
/// source.
MountFailure? _overlayRenameRefusal(
  _SourceMount mount,
  String source,
  String destination,
  String sourcePath,
  String destinationPath,
) {
  final parents = _overlayParents(mount, destination, destinationPath);
  if (parents != null) {
    return parents;
  }
  final sourceParents = _overlayParents(mount, source, sourcePath);
  if (sourceParents != null) {
    return sourceParents;
  }
  final entry = mount.overlay[source];
  if (entry is _OverlayDeleted) {
    return _missingFile(sourcePath);
  }
  final sourceIsDirectory = _overlayIsDirectory(mount, source, entry);
  final mismatch = _overlayTypeMismatch(
    mount,
    destination,
    sourceIsDirectory,
    destinationPath,
  );
  if (mismatch != null) {
    return mismatch;
  }
  if (!sourceIsDirectory) {
    return null;
  }
  final notEmpty = _overlayNotEmpty(mount, destination, destinationPath);
  if (notEmpty != null) {
    return notEmpty;
  }
  if (destination.startsWith('$source/')) {
    return _invalidArgument(sourcePath);
  }

  return null;
}

/// Whether the source of a rename names a directory.
///
/// An entry of the overlay answers for itself, and a path the overlay does
/// not hold names a directory when the source holds one.
bool _overlayIsDirectory(
  _SourceMount mount,
  String relative,
  _OverlayEntry? entry,
) {
  if (entry is _OverlayDirectory) {
    return true;
  }
  if (entry != null) {
    return false;
  }
  final held = mount.lease.lookup(relative);

  return held != null && held.isDirectory;
}

/// Whether the source holds a directory at [relative], a file at it, or
/// nothing at all.
bool? _sourceHoldsDirectory(_SourceMount mount, String relative) {
  final held = mount.lease.lookup(relative);
  if (held == null) {
    return null;
  }

  return held.isDirectory;
}

/// The failure of a rename whose two sides hold different kinds, or null.
///
/// A destination the overlay holds answers for itself, and a tombstone names
/// nothing: the destination is gone and the kinds may differ.
MountFailure? _overlayTypeMismatch(
  _SourceMount mount,
  String destination,
  bool sourceIsDirectory,
  String destinationPath,
) {
  final entry = mount.overlay[destination];
  final destinationIsDirectory = switch (entry) {
    _OverlayDirectory() => true,
    _OverlayFile() || _OverlayRealFileRef() => false,
    _OverlayDeleted() => null,
    null => _sourceHoldsDirectory(mount, destination),
  };
  if (destinationIsDirectory == null) {
    return null;
  }
  if (destinationIsDirectory && !sourceIsDirectory) {
    return _isADirectory(destinationPath);
  }
  if (!destinationIsDirectory && sourceIsDirectory) {
    return _notADirectory(destinationPath);
  }

  return null;
}

/// The failure of a rename onto a directory that holds entries, or null.
///
/// A destination that names a file, a reference or a tombstone names no
/// directory, so nothing is checked.
MountFailure? _overlayNotEmpty(
  _SourceMount mount,
  String destination,
  String destinationPath,
) {
  final entry = mount.overlay[destination];
  final isDirectory = switch (entry) {
    _OverlayDirectory() => true,
    _OverlayFile() || _OverlayRealFileRef() || _OverlayDeleted() => false,
    null => _sourceHoldsDirectory(mount, destination) == true,
  };
  if (!isDirectory) {
    return null;
  }
  if (_overlayHasVisibleChildren(mount, destination)) {
    return _notEmpty(destinationPath);
  }

  return null;
}

/// Moves the entry at [source] to [destination] in the overlay of the mount.
///
/// The plan is checked against the budget of the mount before the overlay
/// changes, so a refused rename leaves the overlay as it was. The source of
/// the mount keeps its file.
MountFailure? _overlayRename(
  _SourceMount mount,
  String source,
  String destination,
  String sourcePath,
) {
  final overlay = mount.overlay;
  final limit = mount.binding.configuration.memoryUsageLimit;
  final held = overlay[source];
  final entry = held ?? _capturedSourceEntry(mount, source);
  if (entry == null) {
    return _missingFile(sourcePath);
  }
  final moves = _overlayMoves(mount, source, destination);
  final planUsage = _overlayPlanUsage(moves);
  final available = limit - overlay.usage;
  if (available < 0 || planUsage > available) {
    return _memoryFailure(limit);
  }
  final captured = _captureRealDescendants(
    mount,
    source,
    destination,
    available - planUsage,
  );
  if (captured == null) {
    return _memoryFailure(limit);
  }
  final replacements = _overlayReplacements(
    overlay,
    source,
    destination,
    entry,
    moves,
    captured,
  );
  if (!_overlayFits(overlay, replacements, limit)) {
    return _memoryFailure(limit);
  }
  _overlayPublish(overlay, source, destination, entry, moves, captured);

  return null;
}

/// The entry the overlay holds for a file or a directory of the source.
///
/// A file is captured as a reference, so the overlay reads its bytes from
/// the source when the feed asks for them. A directory is captured as a
/// directory of its own.
_OverlayEntry? _capturedSourceEntry(_SourceMount mount, String source) {
  final held = mount.lease.lookup(source);
  if (held == null) {
    return null;
  }
  if (held.isDirectory) {
    return _OverlayDirectory(held.modifiedSeconds);
  }

  return _OverlayRealFileRef(source, held.modifiedSeconds, held.byteLength);
}

/// The keys below the source, and the keys they take.
///
/// The entries the overlay holds below the source move with it: the suffix of
/// the old key is appended to the new prefix.
List<(String, String)> _overlayMoves(
  _SourceMount mount,
  String source,
  String destination,
) {
  final sourcePrefix = '$source/';
  final destinationPrefix = '$destination/';
  final moves = <(String, String)>[];
  for (final key in mount.overlay.keys) {
    if (!key.startsWith(sourcePrefix)) {
      continue;
    }
    moves.add((key, '$destinationPrefix${key.substring(sourcePrefix.length)}'));
  }

  return moves;
}

/// The bytes the plan of a move costs.
///
/// Every entry below the source holds its old key twice and its new key
/// once, beside the overhead of the map node.
int _overlayPlanUsage(List<(String, String)> moves) {
  var usage = 0;
  for (final (oldKey, newKey) in moves) {
    usage +=
        _textBytes(oldKey) * 2 + _textBytes(newKey) + _overlayEntryMemoryUsage;
  }

  return usage;
}

/// The descendants of the source directory that the overlay does not shadow.
///
/// The capture is charged the overhead of the pinned reader beside the key
/// of the descendant and the path it keeps, and the budget must hold the
/// whole capture. A capture the budget refuses leaves the rename refused.
List<_OverlayMove>? _captureRealDescendants(
  _SourceMount mount,
  String source,
  String destination,
  int budget,
) {
  final captured = <_OverlayMove>[];
  final sourcePrefix = '$source/';
  final destinationPrefix = '$destination/';
  var usage = _textBytes(source) + _textBytes(sourcePrefix);
  final pending = [source];
  while (pending.isNotEmpty) {
    final current = pending.removeLast();
    for (final name in mount.lease.childNames(current)) {
      final path = '$current/$name';
      if (mount.overlay[path] != null) {
        continue;
      }
      final held = mount.lease.lookup(path);
      if (held == null) {
        continue;
      }
      final capture = _capturedDescendant(
        path,
        '$destinationPrefix${path.substring(sourcePrefix.length)}',
        held,
      );
      usage += capture.$4;
      if (usage > budget) {
        return null;
      }
      captured.add((capture.$1, capture.$2, capture.$3));
      if (held.isDirectory) {
        pending.add(path);
      }
    }
  }

  return captured;
}

/// The capture of one descendant of the source.
///
/// A file is captured as a reference, so the overlay reads its bytes from
/// the source when the feed asks for them.
_OverlayCapture _capturedDescendant(
  String path,
  String moved,
  DirectoryEntry held,
) {
  if (held.isDirectory) {
    return (
      path,
      moved,
      _OverlayDirectory(held.modifiedSeconds),
      _textBytes(path) * 2 + _textBytes(path) + _realDescendantMemoryUsage,
    );
  }

  return (
    path,
    moved,
    _OverlayRealFileRef(path, held.modifiedSeconds, held.byteLength),
    _textBytes(path) + _textBytes(path) + _realDescendantMemoryUsage,
  );
}

/// The entries the overlay publishes in place of the ones it holds.
///
/// The source and the destination come first, and the entries below the
/// source follow: each one leaves its old key and takes its new one.
List<(String, _OverlayEntry)> _overlayReplacements(
  _SourceMountOverlay overlay,
  String source,
  String destination,
  _OverlayEntry entry,
  List<(String, String)> moves,
  List<_OverlayMove> captured,
) {
  final replacements = [
    (source, const _OverlayDeleted()),
    (destination, entry),
  ];
  for (final (oldKey, newKey) in moves) {
    final child = overlay[oldKey];
    if (child == null) {
      continue;
    }
    replacements
      ..add((oldKey, const _OverlayDeleted()))
      ..add((newKey, child));
  }
  for (final (oldKey, newKey, child) in captured) {
    replacements
      ..add((oldKey, const _OverlayDeleted()))
      ..add((newKey, child));
  }

  return replacements;
}

/// Whether the replacements fit the budget of the mount.
///
/// The projection starts at the usage of the overlay. Every replacement takes
/// the charge of the entry it replaces, or the charge of the replacement
/// that came before it when a path is replaced twice, and adds the charge of
/// its own.
bool _overlayFits(
  _SourceMountOverlay overlay,
  List<(String, _OverlayEntry)> replacements,
  int limit,
) {
  var projected = overlay.usage;
  final replaced = <String, int>{};
  for (final (path, entry) in replacements) {
    final current = overlay[path];
    final previous = replaced[path];
    final old =
        previous ?? (current == null ? 0 : _overlayCharge(path, current));
    final charge = _overlayCharge(path, entry);
    projected = projected - old + charge;
    replaced[path] = charge;
  }

  return projected <= limit;
}

/// Publishes the move in the overlay.
///
/// The source and the entries below it leave a tombstone behind, and the
/// destination and the entries below it hold the entries that moved.
void _overlayPublish(
  _SourceMountOverlay overlay,
  String source,
  String destination,
  _OverlayEntry entry,
  List<(String, String)> moves,
  List<_OverlayMove> captured,
) {
  final moved = overlay.remove(source) ?? entry;
  final descendants = <_OverlayMove>[];
  for (final (oldKey, newKey) in moves) {
    final child = overlay.remove(oldKey);
    if (child != null) {
      descendants.add((oldKey, newKey, child));
    }
  }
  descendants.addAll(captured);
  overlay
    ..insertUnchecked(source, const _OverlayDeleted())
    ..insertUnchecked(destination, moved);
  for (final (oldKey, newKey, child) in descendants) {
    overlay
      ..insertUnchecked(oldKey, const _OverlayDeleted())
      ..insertUnchecked(newKey, child);
  }
}

/// One move of the overlay: the key it leaves, the key it takes and the
/// entry it carries.
typedef _OverlayMove = (String, String, _OverlayEntry);

/// One captured descendant of the source: the key it leaves, the key it
/// takes, the entry it carries and the bytes the capture costs.
typedef _OverlayCapture = (String, String, _OverlayEntry, int);
