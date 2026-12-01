import 'package:dart_monty/src/core/mount/abstract_file.dart';
import 'package:dart_monty/src/core/mount/file_content.dart';
import 'package:dart_monty/src/protocol/python_rules.dart';

/// A mutable in-memory file whose content is a String or Uint8List.
final class MemoryFile implements AbstractFile {
  /// Creates a file, normalizing [path] as Python's PurePosixPath does.
  MemoryFile(
    String path,
    Object content, {
    // memory_file_test.dart constructs MemoryFile with default permissions.
    // ignore: never-passed-parameters
    this.permissions = 0x1A4,
  }) : path = purePosixPath(path),
       name = fileName(path),
       _storedContent = checkedContent(content);

  @override
  String path;
  @override
  final String name;
  @override
  int permissions;
  Object _storedContent;
  bool _deleted = false;

  /// The current text or bytes. Other types raise ArgumentError.
  Object get content => _storedContent;

  @override
  bool get deleted => _deleted;
  @override
  Object readContent() => content;
  @override
  // Upstream names this parameter `content` (MemoryFile.write_content); the
  // approved surface keeps that name, so it shadows the getter on purpose.
  // ignore: avoid-shadowing
  void writeContent(Object content) => _storedContent = checkedContent(content);
  @override
  void delete() => _deleted = true;
  @override
  String toString() {
    final preview = _storedContent is String ? "'...'" : "b'...'";

    return 'MemoryFile(path=$path, content=$preview, permissions=$permissions)';
  }
}
