part of 'directory_capability.dart';

/// One entry of a memory directory tree.
final class _MemoryDirectoryNode {
  _MemoryDirectoryNode(this.path) : modifiedSeconds = _nowSeconds();

  /// The canonical relative path of the entry.
  final String path;

  final Map<String, _MemoryDirectoryNode> children =
      <String, _MemoryDirectoryNode>{};

  Uint8List? bytes;

  /// The epoch seconds of the entry's last change.
  double modifiedSeconds;
}

/// The epoch seconds of this moment.
double _nowSeconds() => DateTime.now().millisecondsSinceEpoch / 1000.0;
