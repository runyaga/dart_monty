part of 'source_mount_table.dart';

/// The bytes one overlay entry costs beside its key and its content.
///
/// The charge covers the map node, the key and the metadata of the entry, as
/// the pinned reader charges them.
const int _overlayEntryMemoryUsage = 256;

/// The bytes the kind of an overlay entry costs.
///
/// The pinned reader charges the size of its entry type beside the key and
/// the content of the entry.
const int _overlayEntryKindMemoryUsage = 40;

/// The bytes one captured descendant of the source costs.
///
/// The pinned reader charges the container of the capture beside the key of
/// the descendant and the path it keeps.
const int _realDescendantMemoryUsage = 512;

/// The overlay of one mount.
///
/// The overlay holds what one feed wrote and deleted over the source of the
/// mount. The entries are keyed by their mount-relative path, and the map is
/// ordered so the children of a directory come in the order of their names.
// Upstream: crates/monty-fs/src/overlay_state.rs:33 at 9ccbaffd.
final class _SourceMountOverlay {
  /// The entries the overlay holds, by mount-relative path.
  final SplayTreeMap<String, _OverlayEntry> entries =
      SplayTreeMap<String, _OverlayEntry>(_comparePaths);

  /// The bytes the entries of the overlay retain.
  int usage = 0;

  /// The entry at [key], or null when the overlay holds none.
  _OverlayEntry? operator [](String key) => entries[key];

  /// Publishes [entry] at [key].
  void operator []=(String key, _OverlayEntry entry) => entries[key] = entry;

  /// The keys of the entries, in the order of their names.
  Iterable<String> get keys => entries.keys;

  /// Releases every entry the overlay holds.
  void clear() {
    entries.clear();
    usage = 0;
  }

  /// Removes the entry at [key] and releases its charge.
  _OverlayEntry? remove(String key) {
    final entry = entries.remove(key);
    if (entry != null) {
      usage -= _overlayCharge(key, entry);
    }

    return entry;
  }

  /// Publishes [entry] at [key] after the caller preflighted the update.
  ///
  /// The charge of the entry that was there is released, and the charge of
  /// the new one is taken.
  void insertUnchecked(String key, _OverlayEntry entry) {
    final previous = entries[key];
    final old = previous == null ? 0 : _overlayCharge(key, previous);
    usage = usage - old + _overlayCharge(key, entry);
    entries[key] = entry;
  }
}

/// One entry of the overlay of a mount.
///
/// The overlay holds what one feed wrote and deleted over the source of a
/// mount. A file and a directory of the overlay replace the source entry of
/// the same name, and a tombstone hides it.
sealed class _OverlayEntry {
  const _OverlayEntry();
}

/// A file the overlay holds.
final class _OverlayFile extends _OverlayEntry {
  const _OverlayFile(this.content, this.modifiedSeconds);

  /// The bytes the file holds.
  final Uint8List content;

  /// The epoch seconds of the write.
  final double modifiedSeconds;
}

/// A directory the overlay holds.
final class _OverlayDirectory extends _OverlayEntry {
  const _OverlayDirectory(this.modifiedSeconds);

  /// The epoch seconds of the creation.
  final double modifiedSeconds;
}

/// A tombstone hiding the source entry of its name.
final class _OverlayDeleted extends _OverlayEntry {
  const _OverlayDeleted();
}

/// A reference to a file of the source that a rename moved.
///
/// The path is mount-relative, so a read goes back through the source of the
/// mount and names nothing outside it. The time and the size are the ones
/// the file had when it was captured.
final class _OverlayRealFileRef extends _OverlayEntry {
  const _OverlayRealFileRef(this.relative, this.modifiedSeconds, this.size);

  /// The mount-relative path of the file in the source.
  final String relative;

  /// The epoch seconds of the file when it was captured.
  final double modifiedSeconds;

  /// The size of the file when it was captured.
  final int size;
}

/// One child of a directory the mount shows.
///
/// The entry is the overlay's own entry for the child, or null when the
/// source holds the child and the overlay does not shadow it.
typedef _OverlayChild = ({String name, _OverlayEntry? entry});

/// The seconds since the Unix epoch, as the pinned reader stamps an entry.
double _overlayNow() => DateTime.now().millisecondsSinceEpoch / 1000.0;

/// The bytes one overlay entry costs.
///
/// The key and the content are charged beside the fixed charges of the map
/// node and the kind of the entry.
int _overlayCharge(String key, _OverlayEntry entry) {
  final variable = switch (entry) {
    _OverlayFile(:final content) => content.length,
    _OverlayRealFileRef(:final relative) => _textBytes(relative),
    _OverlayDirectory() || _OverlayDeleted() => 0,
  };

  return _overlayEntryMemoryUsage +
      _textBytes(key) +
      _overlayEntryKindMemoryUsage +
      variable;
}

/// Publishes [entry] at [key] in the overlay of [mount].
///
/// The entry replaces the one the overlay holds at that key, and its charge
/// replaces the old one. The overlay stays within the memory budget of the
/// mount, or nothing is published.
bool _overlayInsert(_SourceMount mount, String key, _OverlayEntry entry) {
  final limit = mount.binding.configuration.memoryUsageLimit;
  final previous = mount.overlay[key];
  final old = previous == null ? 0 : _overlayCharge(key, previous);
  final projected = mount.overlay.usage - old + _overlayCharge(key, entry);
  if (projected > limit) {
    return false;
  }
  mount.overlay[key] = entry;
  mount.overlay.usage = projected;

  return true;
}

/// The entry the mount shows at [relative], or null when nothing is there.
///
/// The overlay answers first: its file and its directory replace the source
/// entry of the same name, and its tombstone hides it.
DirectoryEntry? _overlayVisibleEntry(_SourceMount mount, String relative) {
  final entry = mount.overlay[relative];
  if (entry != null) {
    return switch (entry) {
      _OverlayFile(:final content, :final modifiedSeconds) => DirectoryEntry(
        isDirectory: false,
        byteLength: content.length,
        modifiedSeconds: modifiedSeconds,
      ),
      _OverlayDirectory(:final modifiedSeconds) => DirectoryEntry(
        isDirectory: true,
        byteLength: 0,
        modifiedSeconds: modifiedSeconds,
      ),
      _OverlayRealFileRef(:final modifiedSeconds, :final size) =>
        DirectoryEntry(
          isDirectory: false,
          byteLength: size,
          modifiedSeconds: modifiedSeconds,
        ),
      _OverlayDeleted() => null,
    };
  }

  return mount.lease.lookup(relative);
}

/// The bytes the mount shows at [relative], or null when the file is gone.
///
/// The bytes of an overlay file are its own; the bytes of a file of the
/// source are read from the source. A reference to a file of the source is
/// read from the path it keeps, and the source may have taken the file away
/// since the reference was captured.
// Upstream: crates/monty-fs/src/overlay.rs:736 at 9ccbaffd.
Uint8List? _readBytes(
  _SourceMount mount,
  String relative,
  DirectoryEntry entry,
) {
  final overlay = mount.overlay[relative];
  if (overlay is _OverlayFile) {
    return overlay.content;
  }
  if (overlay is _OverlayRealFileRef) {
    final source = mount.lease.lookup(overlay.relative);
    if (source == null || source.isDirectory) {
      return null;
    }

    return mount.lease.readFile(
      overlay.relative,
      bytesLimit: _availableMemory(mount),
    );
  }

  return mount.lease.readFile(relative, bytesLimit: entry.byteLength);
}

/// Overlay children precede source names, including shadowed source names.
Iterable<_OverlayChild> _overlayChildren(
  _SourceMount mount,
  String relative, {
  bool includeSource = true,
}) sync* {
  final prefix = _overlayPrefix(relative);
  for (final key in mount.overlay.keys) {
    if (!key.startsWith(prefix)) {
      continue;
    }
    final name = key.substring(prefix.length);
    if (name.isEmpty || name.contains('/')) {
      continue;
    }
    yield (name: name, entry: mount.overlay[key]);
  }
  if (!includeSource || mount.overlay[relative] is _OverlayDirectory) {
    // The overlay holds the directory itself, so the source holds nothing
    // the mount shows below it.
    return;
  }
  for (final name in mount.lease.childNames(relative)) {
    yield (name: name, entry: null);
  }
}

/// The prefix the keys of the children of [relative] carry.
String _overlayPrefix(String relative) => relative.isEmpty ? '' : '$relative/';

/// Whether a tombstone hides the child.
bool _overlayHidden(_OverlayChild child) => child.entry is _OverlayDeleted;

/// Whether the directory at [relative] holds a child the mount shows.
///
/// A tombstone hides the child of the source of the same name, and the
/// overlay's own children count whether they are files or directories.
bool _overlayHasVisibleChildren(_SourceMount mount, String relative) {
  final prefix = _overlayPrefix(relative);
  for (final key in mount.overlay.keys) {
    if (key == relative || !key.startsWith(prefix)) {
      continue;
    }
    if (mount.overlay[key] is! _OverlayDeleted) {
      return true;
    }
  }
  for (final name in mount.lease.childNames(relative)) {
    final key = prefix.isEmpty ? name : '$prefix$name';
    if (mount.overlay[key] is! _OverlayDeleted) {
      return true;
    }
  }

  return false;
}

/// The failure of a path whose parents are not directories, or null when
/// they are.
///
/// Every component of the parent chain is a directory: an overlay directory
/// answers for itself, and a component the overlay does not hold must be a
/// directory of the source. Anything else refuses the path.
MountFailure? _overlayParents(
  _SourceMount mount,
  String relative,
  String path,
) {
  final separator = relative.lastIndexOf('/');
  if (separator < 0) {
    return null;
  }
  final parents = relative.substring(0, separator);
  var current = '';
  for (final component in parents.split('/')) {
    current = current.isEmpty ? component : '$current/$component';
    final entry = mount.overlay[current];
    if (entry is _OverlayDirectory) {
      continue;
    }
    if (entry != null) {
      return _missingFile(path);
    }
    final source = mount.lease.lookup(current);
    if (source == null || !source.isDirectory) {
      return _missingFile(path);
    }
  }

  return null;
}

/// The failure of a write to a directory, or null when the path names one.
///
/// An overlay directory answers for itself, and an overlay file or a
/// tombstone shadows the source. A source directory is refused as well.
MountFailure? _overlayTarget(
  _SourceMount mount,
  String relative,
  String path,
) {
  final entry = mount.overlay[relative];
  if (entry is _OverlayDirectory) {
    return _isADirectory(path);
  }
  if (entry != null) {
    return null;
  }
  final source = mount.lease.lookup(relative);
  if (source != null && source.isDirectory) {
    return _isADirectory(path);
  }

  return null;
}

/// Answers a write to the overlay of the mount.
///
/// The write budget is checked before the path is validated, as the pinned
/// reader checks it before it opens the file. The parents of the path come
/// next, and the target after them.
Uint8List? _writeOverlay(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String relative,
  _WritePayload payload,
) {
  return switch (request.operation) {
    pb.OsCall_Call.writeText || pb.OsCall_Call.writeBytes => _writeOverlayFile(
      mount,
      call,
      relative,
      request.path,
      payload,
    ),
    pb.OsCall_Call.appendText ||
    pb.OsCall_Call.appendBytes => _appendOverlayFile(
      mount,
      call,
      relative,
      request.path,
      payload,
    ),
    _ => null,
  };
}

/// Writes the bytes of a payload to the overlay of the mount.
///
/// The file is published in the overlay, and the write budget is charged
/// only when it was published.
Uint8List? _writeOverlayFile(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
  _WritePayload payload,
) {
  final failure = _publishOverlayFile(mount, relative, path, payload);
  if (failure != null) {
    return _failureReply(call.callId, failure, existence: false);
  }

  return _valueReply(call.callId, MontyInt(payload.count));
}

/// Publishes the bytes of a payload as the file at [relative] in the overlay
/// of the mount, or the failure that refused them.
///
/// The write budget is checked before the path is validated, as the pinned
/// reader checks it before it opens the file. The parents of the path come
/// next, and the target after them. The budget is charged only when the
/// file was published.
MountFailure? _publishOverlayFile(
  _SourceMount mount,
  String relative,
  String path,
  _WritePayload payload,
) {
  final bytes = payload.bytes.length;
  final refusal = mount.checkWriteBytes(bytes);
  if (refusal != null) {
    return refusal;
  }
  final parents = _overlayParents(mount, relative, path);
  if (parents != null) {
    return parents;
  }
  final target = _overlayTarget(mount, relative, path);
  if (target != null) {
    return target;
  }
  final entry = _OverlayFile(
    Uint8List.fromList(payload.bytes),
    _overlayNow(),
  );
  if (!_overlayInsert(mount, relative, entry)) {
    return _memoryFailure(mount.binding.configuration.memoryUsageLimit);
  }
  mount.commitWriteBytes(bytes);

  return null;
}

/// Appends the bytes of a payload to the file the overlay shows.
///
/// An overlay file is extended where it lies. A source file is copied into
/// the overlay with the appended bytes, and the copy is charged the whole of
/// its content. The write budget is charged with the appended bytes alone,
/// unless the file is still in the source: then the copy is charged as well,
/// as the pinned reader charges the memory the copy takes.
Uint8List? _appendOverlayFile(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
  _WritePayload payload,
) {
  final parents = _overlayParents(mount, relative, path);
  if (parents != null) {
    return _failureReply(call.callId, parents, existence: false);
  }
  final target = _overlayTarget(mount, relative, path);
  if (target != null) {
    return _failureReply(call.callId, target, existence: false);
  }
  final entry = mount.overlay[relative];
  final overlayFile = entry is _OverlayFile;
  final existing = overlayFile
      ? entry.content.length
      : _overlayExistingLength(mount, relative);
  final charged = _overlayChargedBytes(
    mount,
    overlayFile: overlayFile,
    existing: existing,
    appended: payload.bytes.length,
  );
  final refusal = mount.checkWriteBytes(charged);
  if (refusal != null) {
    return _failureReply(call.callId, refusal, existence: false);
  }
  final published = overlayFile
      ? _extendOverlayFile(mount, relative, entry, payload)
      : _copyOverlayFile(mount, relative, existing, payload);
  if (!published) {
    final limit = mount.binding.configuration.memoryUsageLimit;

    return _failureReply(call.callId, _memoryFailure(limit), existence: false);
  }
  mount.commitWriteBytes(charged);

  return _valueReply(call.callId, MontyInt(payload.count));
}

/// Extends the file of the overlay with the bytes of the payload.
///
/// The overlay keeps the content it holds, and the appended bytes are
/// charged to it.
bool _extendOverlayFile(
  _SourceMount mount,
  String relative,
  _OverlayFile file,
  _WritePayload payload,
) {
  final limit = mount.binding.configuration.memoryUsageLimit;
  final projected = mount.overlay.usage + payload.bytes.length;
  if (projected > limit) {
    return false;
  }
  final content = Uint8List.fromList([...file.content, ...payload.bytes]);
  mount.overlay[relative] = _OverlayFile(content, _overlayNow());
  mount.overlay.usage = projected;

  return true;
}

/// Copies the file of the source into the overlay and appends the bytes of
/// the payload to the copy.
///
/// The copy holds the whole of the content, and the budget of the mount must
/// hold it beside the bytes of the payload.
// Upstream: crates/monty-fs/src/overlay.rs:723 at 9ccbaffd.
bool _copyOverlayFile(
  _SourceMount mount,
  String relative,
  int existing,
  _WritePayload payload,
) {
  final limit = mount.binding.configuration.memoryUsageLimit;
  final combined = existing + payload.bytes.length;
  final previous = mount.overlay[relative];
  final old = previous == null ? 0 : _overlayCharge(relative, previous);
  final projected =
      mount.overlay.usage -
      old +
      _overlayEntryMemoryUsage +
      _textBytes(relative) +
      _overlayEntryKindMemoryUsage +
      combined;
  if (projected > limit) {
    return false;
  }
  if (combined > _availableMemory(mount)) {
    return false;
  }
  final content = Uint8List.fromList([
    ..._overlayExistingBytes(mount, relative, existing),
    ...payload.bytes,
  ]);
  mount.overlay[relative] = _OverlayFile(content, _overlayNow());
  mount.overlay.usage = projected;

  return true;
}

/// The bytes the write budget is charged with for an append.
///
/// The appended bytes are charged alone, unless the file is still in the
/// source and the feed has a budget: then the copy into the overlay is
/// charged as well, as the pinned reader charges the memory it takes.
int _overlayChargedBytes(
  _SourceMount mount, {
  required bool overlayFile,
  required int existing,
  required int appended,
}) {
  if (mount.binding.configuration.writeBytesLimit != null && !overlayFile) {
    return existing + appended;
  }

  return appended;
}

/// The length of the file the overlay shows, when it is still in the source.
///
/// A reference to a file of the source is measured at the path it keeps.
int _overlayExistingLength(_SourceMount mount, String relative) {
  final entry = mount.overlay[relative];
  if (entry is _OverlayDeleted) {
    return 0;
  }
  final path = entry is _OverlayRealFileRef ? entry.relative : relative;
  final source = mount.lease.lookup(path);
  if (source == null || source.isDirectory) {
    return 0;
  }

  return source.byteLength;
}

/// The bytes of the file the overlay shows, when it is still in the source.
///
/// A reference to a file of the source is read at the path it keeps.
Uint8List _overlayExistingBytes(
  _SourceMount mount,
  String relative,
  int length,
) {
  final entry = mount.overlay[relative];
  if (entry is _OverlayDeleted || length == 0) {
    return Uint8List(0);
  }
  final path = entry is _OverlayRealFileRef ? entry.relative : relative;

  return mount.lease.readFile(path, bytesLimit: length);
}

/// Answers a directory creation in the overlay of the mount.
///
/// A directory that is already there is accepted when the call asks for it,
/// and refused otherwise. The missing parents of the path are created in the
/// overlay when the call asks for them.
Uint8List? _mkdirOverlay(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
) {
  final existing = _mkdirExisting(mount, call, relative, path);
  if (existing != null) {
    return existing;
  }
  final failure = call.mkdir.parents
      ? _createOverlayParents(mount, relative)
      : _overlayParents(mount, relative, path);
  if (failure != null) {
    return _failureReply(call.callId, failure, existence: false);
  }
  if (!_overlayInsert(mount, relative, _OverlayDirectory(_overlayNow()))) {
    return _failureReply(
      call.callId,
      _memoryFailure(mount.binding.configuration.memoryUsageLimit),
      existence: false,
    );
  }

  return _valueReply(call.callId, const MontyNone());
}

/// The answer of a directory creation that names an entry that is already
/// there, or null when the directory may be created.
///
/// A tombstone names nothing, so the directory may be created over it.
// Upstream: crates/monty-fs/src/overlay.rs:847 at 9ccbaffd.
Uint8List? _mkdirExisting(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
) {
  final entry = mount.overlay[relative];
  if (entry is _OverlayDirectory) {
    return call.mkdir.existOk
        ? _valueReply(call.callId, const MontyNone())
        : _failureReply(call.callId, _alreadyExists(path), existence: false);
  }
  if (_overlayIsFile(entry)) {
    return _failureReply(call.callId, _alreadyExists(path), existence: false);
  }
  if (entry != null) {
    return null;
  }
  final source = mount.lease.lookup(relative);
  if (source == null) {
    return null;
  }
  if (source.isDirectory && call.mkdir.existOk) {
    return _valueReply(call.callId, const MontyNone());
  }

  return _failureReply(call.callId, _alreadyExists(path), existence: false);
}

/// Creates the missing parents of [relative] in the overlay of the mount.
///
/// A parent the source holds as a directory needs no entry of its own. A
/// parent that is a file refuses the path, and a parent that is there
/// neither way is created.
// Upstream: crates/monty-fs/src/overlay.rs:907 at 9ccbaffd.
MountFailure? _createOverlayParents(_SourceMount mount, String relative) {
  var current = '';
  for (final component in relative.split('/')) {
    current = current.isEmpty ? component : '$current/$component';
    final source = _overlayVisibleEntry(mount, current);
    if (source != null) {
      if (!source.isDirectory) {
        return _notADirectory(_mountChildPath(mount, current));
      }
      continue;
    }
    if (!_overlayInsert(mount, current, _OverlayDirectory(_overlayNow()))) {
      return _memoryFailure(mount.binding.configuration.memoryUsageLimit);
    }
  }

  return null;
}

/// The virtual path of [relative] below the mount.
String _mountChildPath(_SourceMount mount, String relative) =>
    _childPath(mount.virtualPath, relative);

/// Answers a removal of a file in the overlay of the mount.
///
/// The file is removed from the overlay, and a file of the source is hidden
/// by a tombstone. The source is left as it is.
// Upstream: crates/monty-fs/src/overlay.rs:968 at 9ccbaffd.
Uint8List? _unlinkOverlay(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
) {
  final entry = mount.overlay[relative];
  if (_overlayIsFile(entry)) {
    if (!_overlayInsert(mount, relative, const _OverlayDeleted())) {
      return _failureReply(
        call.callId,
        _memoryFailure(mount.binding.configuration.memoryUsageLimit),
        existence: false,
      );
    }

    return _valueReply(call.callId, const MontyNone());
  }
  if (entry is _OverlayDirectory) {
    return _failureReply(call.callId, _isADirectory(path), existence: false);
  }
  if (entry is _OverlayDeleted) {
    return _failureReply(call.callId, _missingFile(path), existence: false);
  }
  final parents = _overlayParents(mount, relative, path);
  if (parents != null) {
    return _failureReply(call.callId, parents, existence: false);
  }
  final source = mount.lease.lookup(relative);
  if (source == null) {
    return _failureReply(call.callId, _missingFile(path), existence: false);
  }
  if (source.isDirectory) {
    return _failureReply(call.callId, _isADirectory(path), existence: false);
  }
  if (!_overlayInsert(mount, relative, const _OverlayDeleted())) {
    return _failureReply(
      call.callId,
      _memoryFailure(mount.binding.configuration.memoryUsageLimit),
      existence: false,
    );
  }

  return _valueReply(call.callId, const MontyNone());
}

/// Answers a removal of a directory in the overlay of the mount.
///
/// The directory must be empty in the view the mount shows, and the root of
/// the mount is never removed.
// Upstream: crates/monty-fs/src/overlay.rs:1020 at 9ccbaffd.
Uint8List? _rmdirOverlay(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
) {
  if (relative.isEmpty) {
    return _failureReply(
      call.callId,
      _mountRootFailure(path),
      existence: false,
    );
  }
  final entry = mount.overlay[relative];
  if (_overlayIsFile(entry)) {
    return _failureReply(call.callId, _notADirectory(path), existence: false);
  }
  if (entry is _OverlayDeleted) {
    return _failureReply(call.callId, _missingFile(path), existence: false);
  }
  if (entry is _OverlayDirectory) {
    if (_overlayHasVisibleChildren(mount, relative)) {
      return _failureReply(call.callId, _notEmpty(path), existence: false);
    }
  } else {
    final failure = _rmdirSourceFailure(mount, relative, path);
    if (failure != null) {
      return _failureReply(call.callId, failure, existence: false);
    }
  }
  if (!_overlayInsert(mount, relative, const _OverlayDeleted())) {
    return _failureReply(
      call.callId,
      _memoryFailure(mount.binding.configuration.memoryUsageLimit),
      existence: false,
    );
  }

  return _valueReply(call.callId, const MontyNone());
}

/// The failure of a removal of a directory the source holds, or null when
/// the directory may be removed.
MountFailure? _rmdirSourceFailure(
  _SourceMount mount,
  String relative,
  String path,
) {
  final parents = _overlayParents(mount, relative, path);
  if (parents != null) {
    return parents;
  }
  final source = mount.lease.lookup(relative);
  if (source == null) {
    return _missingFile(path);
  }
  if (!source.isDirectory) {
    return _notADirectory(path);
  }
  if (_overlayHasVisibleChildren(mount, relative)) {
    return _notEmpty(path);
  }

  return null;
}

/// Overlay files and source references both name files.
bool _overlayIsFile(_OverlayEntry? entry) =>
    entry is _OverlayFile || entry is _OverlayRealFileRef;
