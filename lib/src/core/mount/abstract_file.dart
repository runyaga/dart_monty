import 'package:dart_monty/src/core/mount/file_content.dart';

/// A host file in OSAccess's in-memory namespace.
///
/// Implementations may live outside this library and use typed content.
abstract interface class AbstractFile {
  /// The current POSIX path, mutable when a directory is renamed.
  String get path;
  set path(String value);

  /// The basename at construction.
  String get name;

  /// Unix permission bits used by stat.
  int get permissions;

  /// Whether [delete] has been called.
  bool get deleted;

  /// Reads the current text or bytes.
  FileContent readContent();

  /// Replaces content with the supplied text or shared byte buffer.
  void writeContent(FileContent content);

  /// Marks this file deleted.
  void delete();
}
