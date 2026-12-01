/// The host zoneinfo scanner on a native host: the files under the directory
/// jiff opens, and the names they resolve.
///
/// Internal to the package. Nothing here is exported.
library;

import 'dart:io';

import 'package:dart_monty/src/transport/zone_database_scanner.dart'
    show ZoneDatabaseScanner;
import 'package:dart_monty/src/transport/zone_database_tzif.dart'
    show isWholeTzif;

/// Scans the host's zoneinfo directory.
ZoneDatabaseScanner platformZoneDatabaseScanner() =>
    const _ZoneDatabaseScannerIo();

/// The scanner on a platform with a filesystem.
final class _ZoneDatabaseScannerIo implements ZoneDatabaseScanner {
  const _ZoneDatabaseScannerIo();

  /// Whether [zones] resolve [name], or null for none.
  @override
  bool? zoneKnownIn(Map<String, String>? zones, String name) {
    if (zones == null) return null;
    final path = zones[name.toLowerCase()];
    if (path == null) return false;
    try {
      return isWholeTzif(File(path).readAsBytesSync());
    } on FileSystemException {
      return false;
    }
  }

  /// Every file under [root], by its name relative to [root] in lower case,
  /// as jiff's walk lists them: links count as files, and the top-level
  /// `posix` and `right` directories are skipped.
  @override
  Map<String, String> zoneFilesUnder(String root) {
    final zones = <String, String>{};
    final base = Directory(root);
    if (!base.existsSync()) return zones;
    final prefix = '${base.path}/';
    try {
      for (final entry in base.listSync(recursive: true, followLinks: false)) {
        if (entry is Directory) continue;
        final relative = entry.path
            .substring(prefix.length)
            .replaceAll(Platform.pathSeparator, '/');
        if (relative.startsWith('posix/') || relative.startsWith('right/')) {
          continue;
        }
        zones[relative.toLowerCase()] = entry.path;
      }
    } on FileSystemException {
      return zones;
    }

    return zones;
  }
}
