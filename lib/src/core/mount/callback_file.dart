import 'package:dart_monty/src/core/mount/abstract_file.dart';
import 'package:dart_monty/src/core/mount/file_content.dart';
import 'package:dart_monty/src/protocol/python_rules.dart';

/// A virtual file backed by uncached synchronous host callbacks.
///
/// Both callbacks receive the normalized construction path after a rename.
/// They execute with host privileges.
/// Callback failures follow the [host exception text rule](https://github.com/runyaga/dart_monty/blob/main/docs/concepts/security.md#host-exception-text).
final class CallbackFile implements AbstractFile {
  /// Creates a callback file with mutable permissions.
  CallbackFile(this.path, this.read, this.write, {this.permissions = 0x1A4})
    : name = fileName(path),
      _seededPath = purePosixPath(path) {
    path = _seededPath;
  }

  @override
  String path;
  @override
  final String name;
  @override
  int permissions;

  /// Reads the current content for every read, `stat`, and append.
  ///
  /// An append reads before it writes.
  final FileContent Function(String path) read;

  /// Writes replacement content without caching or awaiting the result.
  ///
  /// Appends receive the old and new content combined. A truncating `open`
  /// writes empty content.
  final void Function(String path, FileContent content) write;
  final String _seededPath;
  bool _deleted = false;
  @override
  bool get deleted => _deleted;
  @override
  FileContent readContent() => read(_seededPath);
  @override
  void writeContent(FileContent content) => write(_seededPath, content);
  @override
  void delete() => _deleted = true;
  @override
  String toString() =>
      'CallbackFile(path=$path, read=$read, write=$write, '
      'permissions=$permissions)';
}
