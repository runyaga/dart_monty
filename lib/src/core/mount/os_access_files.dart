part of 'os_access.dart';

final class _OsAccessFiles {
  const _OsAccessFiles(this.tree, this.storage);
  final _OsAccessTree tree;
  final _OsAccessStorage storage;
  MontyInt write(String path, Object data) {
    final entry = tree.lookup(path);
    if (entry is _Directory) throw _fsError(.isADirectoryError, path);
    if (entry is AbstractFile) {
      if (entry is MemoryFile) {
        storage.charge(path, _bytes(entry.content).length, _bytes(data).length);
      }
      entry.writeContent(_fileContent(data));
    } else {
      final parent = tree.parent(path);
      if (parent is! _Directory) throw _fsError(.fileNotFoundError, path);
      storage.charge(path, 0, _bytes(data).length);
      final file = MemoryFile(path, _fileContent(data));
      parent.children[file.name] = file;
      storage.files.add(file);
    }

    return _contentLength(data);
  }

  MontyInt append(String path, Object data) {
    final entry = tree.lookup(path);
    if (entry is _Directory) throw _fsError(.isADirectoryError, path);
    if (entry is! AbstractFile) return write(path, data);
    final content = _appendContent(storage, entry, path, data);
    entry.writeContent(_fileContent(content));

    return _contentLength(data);
  }

  MontyNamedTuple stat(String path) {
    final entry = tree.require(path);

    return entry is AbstractFile
        ? StatResult.fileStat(
            _bytes(entry.readContent()).length,
            mode: entry.permissions,
          )
        : StatResult.dirStat();
  }

  MontyNone unlink(String path) {
    final file = tree.file(path);
    final parent = tree.parent(path);
    if (parent is! _Directory) throw StateError('Expected parent directory');
    _remove(parent, fileName(path));
    storage.release(file);

    return const MontyNone();
  }
}

Object _appendContent(
  _OsAccessStorage storage,
  AbstractFile entry,
  String path,
  Object data,
) {
  final content = _rawContent(entry.readContent());
  if (entry is MemoryFile) {
    final oldSize = _bytes(content).length;
    storage.charge(path, oldSize, oldSize + _bytes(data).length);
  }
  return content is String && data is String
      ? '$content$data'
      : Uint8List.fromList([..._bytes(content), ..._bytes(data)]);
}

MontyInt _contentLength(Object data) => MontyInt(switch (data) {
  String text => text.runes.length,
  _ => (data as Uint8List).length,
});

FileContent _fileContent(Object value) => switch (value) {
  String text => TextFileContent(text),
  Uint8List bytes => BytesFileContent(bytes),
  _ => throw StateError('OSAccess payload must be text or bytes'),
};

Object _rawContent(FileContent content) => switch (content) {
  TextFileContent(:final value) => value,
  BytesFileContent(:final value) => value,
};

Uint8List _bytes(Object content) => switch (_unwrapped(content)) {
  Uint8List bytes => bytes,
  String text => _encoded(text),
  _ => throw StateError('unreachable content'),
};

/// [text] as UTF-8, or Python's `UnicodeEncodeError` for an unpaired
/// surrogate, which Dart would encode as U+FFFD.
Uint8List _encoded(String text) {
  if (surrogateEncodeError(text) case final message?) {
    throw ExternalException(PythonException.unicodeEncodeError, message);
  }

  return Uint8List.fromList(utf8.encode(text));
}

Object _unwrapped(Object content) =>
    content is FileContent ? _rawContent(content) : content;

String _text(FileContent content) => _decodeText(_rawContent(content));

String _decodeText(Object content) {
  if (content is String) return content;
  final bytes = _bytes(content);
  try {
    final decoded = utf8.decode(bytes);
    // Dart strips the leading UTF-8 BOM; Python's bytes.decode() preserves it.
    final hasBom =
        bytes.firstOrNull == 0xEF &&
        bytes.elementAtOrNull(1) == 0xBB &&
        bytes.elementAtOrNull(2) == 0xBF;

    return hasBom ? '\uFEFF$decoded' : decoded;
  } on FormatException {
    throw ExternalException(PythonException.valueError, _utf8Failure(bytes));
  }
}

String _utf8Failure(Uint8List bytes) {
  var start = 0;
  while (start < bytes.length) {
    final byte =
        bytes.elementAtOrNull(start) ??
        (throw StateError('Missing UTF-8 start byte'));
    final width = _utf8Width(byte);
    if (width == 0) {
      return _utf8Message(bytes, start, start + 1, 'invalid start byte');
    }
    for (var offset = 1; offset < width; offset++) {
      final end = start + offset;
      if (end >= bytes.length) {
        return _utf8Message(bytes, start, end, 'unexpected end of data');
      }
      final next =
          bytes.elementAtOrNull(end) ??
          (throw StateError('Missing UTF-8 continuation byte'));
      if (!_continuation(byte, next, offset)) {
        return _utf8Message(bytes, start, end, 'invalid continuation byte');
      }
    }
    start += width;
  }
  throw StateError('UTF-8 decoder rejected valid bytes');
}

bool _continuation(int start, int byte, int offset) {
  if (byte < 0x80 || byte > 0xBF) return false;
  if (offset != 1) return true;

  return switch (start) {
    0xE0 => byte >= 0xA0,
    0xED => byte <= 0x9F,
    0xF0 => byte >= 0x90,
    0xF4 => byte <= 0x8F,
    _ => true,
  };
}

String _utf8Message(Uint8List bytes, int start, int end, String reason) {
  const prefix = "'utf-8' codec can't decode";
  if (end == start + 1) {
    final byte =
        bytes.elementAtOrNull(start) ??
        (throw StateError('Missing UTF-8 error byte'));
    final hex = byte.toRadixString(16).padLeft(2, '0');

    return '$prefix byte 0x$hex in position $start: $reason';
  }

  return '$prefix bytes in position $start-${end - 1}: $reason';
}

int _utf8Width(int byte) => switch (byte) {
  < 0x80 => 1,
  >= 0xC2 && <= 0xDF => 2,
  >= 0xE0 && <= 0xEF => 3,
  >= 0xF0 && <= 0xF4 => 4,
  _ => 0,
};

final class _OsAccessStorage {
  _OsAccessStorage(this.files, this.maxTotalFileBytes) {
    if ((maxTotalFileBytes ?? 0) < 0) {
      throw ArgumentError('maxTotalFileBytes must be non-negative');
    }
    for (final file in files.whereType<MemoryFile>()) {
      _memoryBytes += _bytes(file.content).length;
    }
  }

  final List<AbstractFile> files;
  final int? maxTotalFileBytes;
  int _memoryBytes = 0;

  void charge(String path, int oldSize, int newSize) {
    final cap = maxTotalFileBytes;
    if (newSize > oldSize &&
        cap != null &&
        _memoryBytes + newSize - oldSize > cap) {
      throw ExternalException(
        PythonException.osError,
        '[Errno 28] No space left on device: ${pythonRepr(path)}',
      );
    }
    _memoryBytes += newSize - oldSize;
  }

  void release(AbstractFile file) {
    file.delete();
    files.removeWhere((entry) => identical(entry, file));
    if (file is MemoryFile) _memoryBytes -= _bytes(file.content).length;
  }
}
