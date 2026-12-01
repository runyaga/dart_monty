/// Host paths as the native mount service reports them.
///
/// Internal to the package; nothing here is exported.
library;

/// [path] without Windows' extended-length prefix: `\\?\C:\x` becomes
/// `C:\x` and `\\?\UNC\server\share` becomes `\\server\share`.
String withoutExtendedPrefix(String path) {
  if (path.startsWith(r'\\?\UNC\')) return '\\\\${path.substring(8)}';
  if (path.startsWith(r'\\?\')) return path.substring(4);

  return path;
}
