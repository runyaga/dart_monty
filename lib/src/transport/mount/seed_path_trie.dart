/// Seed paths indexed by component, for conflict checks in linear time.
library;

/// The file paths of a seed, indexed by path component.
final class SeedPathTrie {
  /// Indexes [filePaths] by component.
  SeedPathTrie(Iterable<String> filePaths) {
    for (final path in filePaths) {
      var node = _root;
      for (final component in path.split('/')) {
        node = node.children.putIfAbsent(component, _SeedPathNode.new);
      }
      node.isFile = true;
    }
  }

  final _root = _SeedPathNode();

  /// The nearest file above [path], or null when no file holds it.
  String? fileAncestor(String path) {
    var node = _root;
    var start = 0;
    var end = path.indexOf('/');
    while (end >= 0) {
      final child = node.children[path.substring(start, end)];
      if (child == null) {
        return null;
      }
      if (child.isFile) {
        return path.substring(0, end);
      }
      node = child;
      start = end + 1;
      end = path.indexOf('/', start);
    }

    return null;
  }
}

/// One path component and the components below it.
final class _SeedPathNode {
  final children = <String, _SeedPathNode>{};
  bool isFile = false;
}
