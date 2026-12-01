/// The normalization of a virtual path.
///
/// The normalization is lexical: it never reads the host and never touches a
/// file. The empty and `.` components drop, the `..` components resolve
/// against their parents, and a relative path is rooted at the root.
///
/// Internal to the package; nothing here is exported.
library;

/// Returns the normalized form of [path].
///
/// The path is split as it was given: the normalization drops what the
/// path carries, it does not resolve what the host holds.
String normalizeVirtualPath(String path) {
  final segments = <String>[];
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.') {
      continue;
    }
    if (segment == '..') {
      if (segments.isNotEmpty) {
        segments.removeLast();
      }
      continue;
    }
    segments.add(segment);
  }
  if (segments.isEmpty) {
    return '/';
  }

  return '/${segments.join('/')}';
}
