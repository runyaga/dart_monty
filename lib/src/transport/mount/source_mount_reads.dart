part of 'source_mount_table.dart';

/// The operations the mounts answer from their metadata and paths.
const Set<pb.OsCall_Call> _metadataOperations = {
  pb.OsCall_Call.exists,
  pb.OsCall_Call.isFile,
  pb.OsCall_Call.isDir,
  pb.OsCall_Call.isSymlink,
  pb.OsCall_Call.resolve,
  pb.OsCall_Call.absolute,
  pb.OsCall_Call.stat,
};

/// The operations that read the bytes of a file.
const Set<pb.OsCall_Call> _readOperations = {
  pb.OsCall_Call.readText,
  pb.OsCall_Call.readBytes,
};

/// The largest object a decode failure carries, in bytes.
///
/// A larger file travels without its bytes, and the sandbox then sees a
/// plain `ValueError` carrying the message.
const int _decodeObjectLimit = 64 * 1024;

/// Answers a read call from the bytes of the file its path names.
///
/// The kind of the entry, its existence and the budget are checked first, so
/// a refused read allocates nothing.
Uint8List? _answerRead(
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
  final refusal = _readFailure(mount, entry, normalized);
  if (refusal != null) {
    return _failureReply(call.callId, refusal, existence: false);
  }
  final bytes = _readBytes(mount, relative, entry);
  if (bytes == null) {
    return _failureReply(
      call.callId,
      _missingFile(normalized),
      existence: false,
    );
  }

  return request.operation == pb.OsCall_Call.readBytes
      ? _valueReply(call.callId, MontyBytes(bytes))
      : _textReply(call.callId, bytes);
}

/// The failure of a read of an entry that is not a file, or null.
///
/// A directory is refused, and a file that does not fit the budget of the
/// mount is refused before its bytes are copied.
MountFailure? _readFailure(
  _SourceMount mount,
  DirectoryEntry entry,
  String normalized,
) {
  final current = _currentReadEntry(
    mount,
    _relativeMountPath(normalized, mount.virtualPath),
    entry,
  );
  if (current.isDirectory) {
    return _isADirectory(normalized);
  }
  if (current.byteLength > _availableMemory(mount)) {
    return _memoryFailure(mount.binding.configuration.memoryUsageLimit);
  }

  return null;
}

/// Answers a text read, decoding the bytes as UTF-8.
///
/// The bytes that are not UTF-8 answer the decode failure of the pinned
/// reader, with the range and the reason it names.
Uint8List _textReply(int callId, Uint8List bytes) {
  final invalid = _invalidUtf8(bytes);
  if (invalid == null) {
    return _valueReply(callId, MontyString(_decodeText(bytes)));
  }

  return _decodeFailureReply(callId, bytes, invalid);
}

/// The text the bytes hold.
///
/// The byte order mark is kept: the pinned reader keeps it, and the decoder
/// of this package drops it.
String _decodeText(Uint8List bytes) {
  final text = utf8.decode(bytes);
  if (!_startsWithMark(bytes)) {
    return text;
  }

  return '\uFEFF$text';
}

/// Whether the bytes start with the byte order mark.
bool _startsWithMark(Uint8List bytes) {
  if (bytes.length < 3) {
    return false;
  }
  final first = bytes.firstOrNull;
  final second = bytes.elementAtOrNull(1);
  final third = bytes.elementAtOrNull(2);

  return first == 0xef && second == 0xbb && third == 0xbf;
}

/// The bytes of a file that are not UTF-8, or null when they are.
///
/// The range and the reason follow the pinned reader: the first invalid
/// byte starts the range, a byte that cannot start a sequence ends it, and
/// a sequence cut short by the end of the file runs to the end.
({int start, int end, int firstByte, String reason})? _invalidUtf8(
  Uint8List bytes,
) {
  var index = 0;
  final iterator = bytes.iterator;
  while (iterator.moveNext()) {
    final first = iterator.current;
    if (first < 0x80) {
      index++;
      continue;
    }
    final width = _sequenceWidth(first);
    if (width == 0) {
      return (
        start: index,
        end: index + 1,
        firstByte: first,
        reason: 'invalid start byte',
      );
    }
    final failure = _sequenceFailure(bytes, iterator, index, first, width);
    if (failure != null) {
      return failure;
    }
    index += width;
  }

  return null;
}

/// The failure of the sequence that starts with [first], or null when the
/// sequence is valid.
///
/// The iterator sits on the byte after [first] when the check begins.
({int start, int end, int firstByte, String reason})? _sequenceFailure(
  Uint8List bytes,
  Iterator<int> iterator,
  int index,
  int first,
  int width,
) {
  var offset = 1;
  while (offset < width && iterator.moveNext()) {
    final byte = iterator.current;
    if (!_continuationBytes(first, byte, offset)) {
      return (
        start: index,
        end: index + offset,
        firstByte: first,
        reason: 'invalid continuation byte',
      );
    }
    offset++;
  }
  if (offset < width) {
    return (
      start: index,
      end: bytes.length,
      firstByte: first,
      reason: 'unexpected end of data',
    );
  }

  return null;
}

/// The number of bytes the sequence starting with [first] holds.
///
/// A byte that cannot start a sequence has no width.
int _sequenceWidth(int first) {
  if (first >= 0xc2 && first <= 0xdf) {
    return 2;
  }
  if (first >= 0xe0 && first <= 0xef) {
    return 3;
  }
  if (first >= 0xf0 && first <= 0xf4) {
    return 4;
  }

  return 0;
}

/// Whether [byte] continues the sequence starting with [first].
///
/// The second byte of a sequence is bounded by the range its first byte
/// allows, and every later byte is a plain continuation.
bool _continuationBytes(int first, int byte, int offset) {
  if (offset > 1) {
    return byte >= 0x80 && byte <= 0xbf;
  }
  final (low, high) = _secondByteRanges[first] ?? (0x80, 0xbf);

  return byte >= low && byte <= high;
}

/// The range the second byte of a sequence allows, by the byte that starts
/// it.
///
/// The bytes that are not named allow every continuation byte.
const Map<int, (int, int)> _secondByteRanges = {
  0xe0: (0xa0, 0xbf),
  0xed: (0x80, 0x9f),
  0xf0: (0x90, 0xbf),
  0xf4: (0x80, 0x8f),
};

/// Answers the decode failure of bytes that are not UTF-8.
///
/// The failure names the byte and the range the pinned reader names, and
/// carries the bytes of the file when they fit the payload bound.
Uint8List _decodeFailureReply(
  int callId,
  Uint8List bytes,
  ({int start, int end, int firstByte, String reason}) invalid,
) {
  final raised = pb.RaisedException(
    excType: 'UnicodeDecodeError',
    message: _decodeMessage(invalid),
  );
  if (bytes.length <= _decodeObjectLimit) {
    raised.data = pb.ExcData(
      unicode: pb.UnicodeErrorData(
        encoding: 'utf-8',
        objectBytes: bytes,
        start: Int64(invalid.start),
        end: Int64(invalid.end),
        reason: invalid.reason,
      ),
    );
  }

  return pb.ResumeCall(
    callId: callId == 0 ? null : callId,
    result: pb.ExtFunctionResult(error: raised),
  ).writeToBuffer();
}

/// The message of a decode failure, as the pinned reader words it.
///
/// A range of one byte names the byte, and a wider range names the range.
String _decodeMessage(
  ({int start, int end, int firstByte, String reason}) invalid,
) {
  final hex = invalid.firstByte.toRadixString(16).padLeft(2, '0');

  return invalid.end - invalid.start == 1
      ? "'utf-8' codec can't decode byte 0x$hex in position ${invalid.start}: "
            '${invalid.reason}'
      : "'utf-8' codec can't decode bytes in position ${invalid.start}-"
            '${invalid.end - 1}: ${invalid.reason}';
}

/// The failure of a path no entry answers.
///
/// A path below a file names no directory, so the host reports it as one.
MountFailure _absentFailure(
  _SourceMount mount,
  String relative,
  String path,
) {
  var current = '';
  final components = relative.split('/');
  for (final component in components.take(components.length - 1)) {
    current = _join(current, component);
    final entry = _overlayVisibleEntry(mount, current);
    if (entry == null) break;
    if (!entry.isDirectory) return _notADirectory(path);
  }

  return _missingFile(path);
}

/// The failure of a path that names a file where a directory is needed.
MountFailure _notADirectory(String path) => MountFailure(
  excType: 'NotADirectoryError',
  message: "[Errno 20] Not a directory: '$path'",
  attributes: {
    'errno': const MontyInt(20),
    'strerror': const MontyString('Not a directory'),
    'filename': MontyString(path),
  },
);

/// The failure of a path that names a directory.
MountFailure _isADirectory(String path) => MountFailure(
  excType: 'IsADirectoryError',
  message: "[Errno 21] Is a directory: '$path'",
  attributes: {
    'errno': const MontyInt(21),
    'strerror': const MontyString('Is a directory'),
    'filename': MontyString(path),
  },
);

/// The failure of a file that does not fit the mount's memory budget.
MountFailure _memoryFailure(int limit) => MountFailure(
  excType: 'MemoryError',
  message: 'mount memory usage limit of ${_formatBytes(limit)} exceeded',
);

/// The byte count as the pinned formatter shows it.
///
/// Below a thousand the count is whole bytes. Above it the count is a
/// kilobyte, a megabyte, a gigabyte or a terabyte, with one decimal place
/// that drops when the count is whole.
String _formatBytes(int bytes) {
  const kilobyte = 1000;
  const megabyte = 1000000;
  const gigabyte = 1000000000;
  const terabyte = 1000000000000;
  if (bytes < kilobyte) {
    return '$bytes bytes';
  }
  final (value, unit) = switch (bytes) {
    < megabyte => (bytes / kilobyte, 'KB'),
    < gigabyte => (bytes / megabyte, 'MB'),
    < terabyte => (bytes / gigabyte, 'GB'),
    _ => (bytes / terabyte, 'TB'),
  };
  final tenths = (value * 10).round() % 10;
  if (tenths == 0) {
    return '${value.toStringAsFixed(0)} $unit';
  }

  return '${_oneDecimal(value)} $unit';
}

/// The value with one decimal, as the pinned formatter rounds it.
///
/// The value is divided in binary, so a count that ends in a half is
/// rounded to the even digit, as the exact decimal of the count does.
String _oneDecimal(double value) {
  final scaled = value * 10;
  final hundred = value * 100;
  final isHalf = hundred == hundred.roundToDouble() && hundred.truncate().isOdd;
  var rounded = scaled.round();
  if (isHalf) {
    final lower = scaled.floor();
    rounded = lower.isOdd ? lower + 1 : lower;
  }

  return (rounded / 10).toStringAsFixed(1);
}

/// Answers the call from the mounts' metadata, or null when no mount
/// covers its path and the fallback serves it.
Uint8List? _answerMetadata(
  List<_SourceMount> mounts,
  pb.OsCall call,
  _SourceRequest request,
) {
  final normalized = normalizeVirtualPath(request.path);
  final mount = _mountFor(mounts, normalized);
  if (mount == null) {
    return null;
  }
  final entry = _overlayVisibleEntry(
    mount,
    _relativeMountPath(normalized, mount.virtualPath),
  );

  return switch (request.operation) {
    pb.OsCall_Call.exists ||
    pb.OsCall_Call.isFile ||
    pb.OsCall_Call.isDir ||
    pb.OsCall_Call.isSymlink => _predicateReply(
      call.callId,
      request.operation,
      entry,
    ),
    // The paths arrive absolute, and a source has no link to resolve, so
    // both name the normalized virtual path the call already carries.
    pb.OsCall_Call.resolve || pb.OsCall_Call.absolute => _valueReply(
      call.callId,
      MontyString(normalized),
    ),
    pb.OsCall_Call.stat => _statReply(
      call.callId,
      normalized,
      entry,
      mount,
      _relativeMountPath(normalized, mount.virtualPath),
    ),
    _ => null,
  };
}

/// Answers one predicate call from the entry its path resolved to.
Uint8List _predicateReply(
  int callId,
  pb.OsCall_Call operation,
  DirectoryEntry? entry,
) => switch (operation) {
  pb.OsCall_Call.exists => _valueReply(callId, MontyBool(entry != null)),
  pb.OsCall_Call.isFile => _valueReply(
    callId,
    MontyBool(entry?.isDirectory == false),
  ),
  pb.OsCall_Call.isDir => _valueReply(
    callId,
    MontyBool(entry?.isDirectory == true),
  ),
  // A source tree holds no symlinks, so nothing it names is one.
  _ => _valueReply(callId, const MontyBool(false)),
};

/// Answers a stat call from one entry's metadata.
///
/// A missing entry, and an entry below a file, answer the failure of the
/// path the call named.
Uint8List? _statReply(
  int callId,
  String normalized,
  DirectoryEntry? entry,
  _SourceMount mount,
  String relative,
) {
  if (entry == null) {
    return _failureReply(
      callId,
      _absentFailure(mount, relative, normalized),
      existence: false,
    );
  }

  return _valueReply(callId, _sourceStat(entry));
}

/// The `stat_result` tuple of one source entry.
///
/// The tuple is built here rather than through the host's `StatResult`,
/// which belongs to the layer above: a mount answers from its own values.
MontyNamedTuple _sourceStat(DirectoryEntry entry) {
  final time = MontyFloat(entry.modifiedSeconds);
  final isDirectory = entry.isDirectory;

  return MontyNamedTuple(
    typeName: 'StatResult',
    fieldNames: const [
      'st_mode',
      'st_ino',
      'st_dev',
      'st_nlink',
      'st_uid',
      'st_gid',
      'st_size',
      'st_atime',
      'st_mtime',
      'st_ctime',
    ],
    items: [
      MontyInt(isDirectory ? 0x41ED : 0x81A4),
      const MontyInt(0),
      const MontyInt(0),
      MontyInt(isDirectory ? 2 : 1),
      const MontyInt(0),
      const MontyInt(0),
      MontyInt(isDirectory ? 4096 : entry.byteLength),
      time,
      time,
      time,
    ],
  );
}

/// The failure of a path no entry answers.
MountFailure _missingFile(String path) => MountFailure(
  excType: 'FileNotFoundError',
  message: "[Errno 2] No such file or directory: '$path'",
  attributes: {
    'errno': const MontyInt(2),
    'strerror': const MontyString('No such file or directory'),
    'filename': MontyString(path),
  },
);

/// Answers the call with [value].
Uint8List _valueReply(int callId, MontyValue value) {
  final writer = ArenaWriter();
  final index = writer.add(value);

  return pb.ResumeCall(
    callId: callId == 0 ? null : callId,
    result: pb.ExtFunctionResult(returnValue: index),
    values: writer.arena,
  ).writeToBuffer();
}

/// A renamed source reference reads the current file within available memory.
DirectoryEntry _currentReadEntry(
  _SourceMount mount,
  String relative,
  DirectoryEntry captured,
) {
  final overlay = mount.overlay[relative];

  return overlay is _OverlayRealFileRef
      ? mount.lease.lookup(overlay.relative) ?? captured
      : captured;
}
