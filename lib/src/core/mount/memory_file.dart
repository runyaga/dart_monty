import 'package:dart_monty/src/core/mount/abstract_file.dart';
import 'package:dart_monty/src/core/mount/file_content.dart';
import 'package:dart_monty/src/protocol/python_rules.dart';

/// A mutable in-memory file.
final class MemoryFile implements AbstractFile {
  /// Creates a file with shared content and a normalized PurePosixPath.
  MemoryFile(
    String path,
    FileContent content, {
    // memory_file_test.dart constructs MemoryFile with default permissions.
    // ignore: never-passed-parameters
    this.permissions = 0x1A4,
  }) : path = purePosixPath(path),
       name = fileName(path),
       _storedContent = content;

  @override
  String path;
  @override
  final String name;
  @override
  int permissions;
  FileContent _storedContent;
  bool _deleted = false;

  /// The current text or bytes.
  FileContent get content => _storedContent;

  @override
  bool get deleted => _deleted;
  @override
  FileContent readContent() => content;
  @override
  // Upstream names this parameter `content` (MemoryFile.write_content); the
  // approved surface keeps that name, so it shadows the getter on purpose.
  // ignore: avoid-shadowing
  void writeContent(FileContent content) => _storedContent = content;
  @override
  void delete() => _deleted = true;
  @override
  String toString() {
    final preview = _storedContent is TextFileContent ? "'...'" : "b'...'";

    return 'MemoryFile(path=$path, content=$preview, permissions=$permissions)';
  }
}
