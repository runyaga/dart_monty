import 'dart:typed_data';

import 'package:dart_monty/src/protocol/python_rules.dart';
import 'package:meta/meta.dart';

/// File data represented as text or bytes.
sealed class FileContent {
  const FileContent();
}

/// File data backed by the supplied byte buffer.
@immutable
final class BytesFileContent extends FileContent {
  /// Creates byte content without copying [value].
  const BytesFileContent(this.value);

  /// The shared byte buffer.
  final Uint8List value;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! BytesFileContent || value.length != other.value.length) {
      return false;
    }
    for (var i = 0; i < value.length; i++) {
      if (value[i] != other.value[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(runtimeType, Object.hashAll(value));

  @override
  String toString() => 'BytesFileContent(value: $value)';
}

/// File data backed by a string.
@immutable
final class TextFileContent extends FileContent {
  /// Creates text content.
  const TextFileContent(this.value);

  /// The file text.
  final String value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TextFileContent && value == other.value;

  @override
  int get hashCode => Object.hash(runtimeType, value);

  @override
  String toString() => 'TextFileContent(value: $value)';
}

/// PurePosixPath.name; roots and the empty path have no name.
String fileName(String path) {
  final normalized = purePosixPath(path);
  if (normalized == '/' || normalized == '//' || normalized == '.') return '';

  return normalized.split('/').lastOrNull ?? '';
}
