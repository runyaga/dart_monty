part of 'os_access.dart';

final class _OsAccessTree {
  _OsAccessTree() {
    entries.children['/'] = _Directory();
  }

  final _Directory entries = _Directory();

  void seed(List<AbstractFile> files, String root) {
    for (final file in files) {
      file.path = purePosixPath(
        file.path.startsWith('/') ? file.path : _joinPath(root, file.path),
      );
      final parts = _parts(file.path);
      final subtree = _seedParent(entries, parts, file);
      final name = parts.lastOrNull ?? '';
      final entry = subtree.children[name];
      if (entry is _Directory) {
        throw ArgumentError(
          'Cannot put file $file at path of directory ${_directoryText(entry)}',
        );
      }
      subtree.children[name] = file;
    }
  }

  Object? lookup(String path, {bool strict = true}) {
    final parts = _parts(path);
    _validateLookupParts(parts);
    return _lookupParts(entries, parts, path, strict);
  }

  Object require(String path) =>
      lookup(path) ?? (throw _fsError(.fileNotFoundError, path));
  AbstractFile file(String path) {
    final entry = require(path);
    if (entry is AbstractFile) return entry;
    throw _fsError(.isADirectoryError, path);
  }

  _Directory directory(String path) {
    final entry = require(path);
    if (entry is _Directory) return entry;
    throw _fsError(.notADirectoryError, path);
  }

  Object? parent(String path) => lookup(_parentPath(path));
}

Object? _lookupParts(
  _Directory entry,
  List<String> parts,
  String path,
  bool strict,
) {
  Object? current = entry;
  for (final part in parts) {
    if (current is AbstractFile && strict) {
      throw _fsError(.notADirectoryError, path);
    }
    if (current is! _Directory) return null;
    current = current.children[part];
  }

  return current;
}

void _validateLookupParts(List<String> parts) {
  if (parts.isEmpty) {
    throw const ExternalException(
      PythonException.valueError,
      'not enough values to unpack (expected at least 1, got 0)',
    );
  }
}

final class _Directory {
  final Map<String, Object> children = {};
}

_Directory _seedParent(
  _Directory root,
  List<String> parts,
  AbstractFile file,
) {
  var subtree = root;
  for (final part in parts.take(parts.length - 1)) {
    final entry = subtree.children.putIfAbsent(part, _Directory.new);
    if (entry is! _Directory) {
      throw ArgumentError(
        'Cannot put file $file within sub-directory of file $entry',
      );
    }
    subtree = entry;
  }

  return subtree;
}

String _directoryText(_Directory directory) {
  final items = directory.children.entries.map(
    (entry) => '${pythonRepr(entry.key)}: ${_entryText(entry.value)}',
  );

  return '{${items.join(', ')}}';
}

String _entryText(Object entry) =>
    entry is _Directory ? _directoryText(entry) : entry.toString();

List<String> _parts(String path) {
  final normalized = purePosixPath(path);

  return [
    if (normalized.startsWith('//'))
      '//'
    else if (normalized.startsWith('/'))
      '/',
    ...normalized.split('/').where((p) => p.isNotEmpty && p != '.'),
  ];
}

String _parentPath(String path) {
  final parts = _parts(path);
  if (parts.length <= 1) return path.startsWith('/') ? path : '.';
  final parent = parts.take(parts.length - 1).toList();
  final root = parent.firstOrNull ?? '';

  return root.startsWith('/')
      ? root + parent.skip(1).join('/')
      : parent.join('/');
}

ExternalException _fsError(
  PythonException type,
  String path, [
  String? target,
]) => ExternalException(type, _fsErrorMessage(type, path, target));

String _fsErrorMessage(PythonException type, String path, String? target) {
  final prefix = switch (type) {
    PythonException.fileNotFoundError => '[Errno 2] No such file or directory',
    PythonException.fileExistsError => '[Errno 17] File exists',
    PythonException.isADirectoryError => '[Errno 21] Is a directory',
    PythonException.notADirectoryError => '[Errno 20] Not a directory',
    _ =>
      target == null
          ? '[Errno 39] Directory not empty'
          : '[Errno 66] Directory not empty',
  };

  return '$prefix: ${pythonRepr(path)}'
      '${target == null ? '' : ' -> ${pythonRepr(target)}'}';
}

void _remove(_Directory directory, String name) {
  if (!directory.children.containsKey(name)) {
    throw ExternalException(PythonException.keyError, pythonRepr(name));
  }
  directory.children.remove(name);
}

String _joinPath(String base, String child) =>
    purePosixPath('${base.endsWith('/') ? base : '$base/'}$child');
