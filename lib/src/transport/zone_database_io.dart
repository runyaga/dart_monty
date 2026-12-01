/// The zoneinfo directory jiff (the worker's tz library) opens on a native
/// host: `TZDIR`, else the first of its default directories that holds any
/// zone (jiff 0.2 `tz/db/zoneinfo/enabled.rs`, `Database::from_env`).
///
/// Internal to the package. Nothing here is exported.
library;

import 'dart:io';

import 'package:dart_monty/src/transport/zone_database.dart' show ZoneDatabase;
import 'package:dart_monty/src/transport/zone_database_scanner.dart'
    show platformZoneDatabaseScanner;

/// The host's zoneinfo directory, read once per isolate.
ZoneDatabase platformZoneDatabase() => const _ZoneDatabaseIo();

/// The host lookup on a platform with a filesystem.
final class _ZoneDatabaseIo implements ZoneDatabase {
  const _ZoneDatabaseIo();

  /// The host's zones, lower-cased name to path, read once.
  static final Map<String, String>? _zones = _open();

  @override
  bool? hostZoneKnown(String name) =>
      platformZoneDatabaseScanner().zoneKnownIn(_zones, name);
}

/// jiff's default directories, after `TZDIR`.
const List<String> _defaultDirectories = [
  '/usr/share/zoneinfo',
  '/usr/share/lib/zoneinfo',
  '/etc/zoneinfo',
];

Map<String, String>? _open() {
  final tzdir = Platform.environment['TZDIR'];
  for (final dir in [?tzdir, ..._defaultDirectories]) {
    final zones = platformZoneDatabaseScanner().zoneFilesUnder(dir);
    if (zones.isNotEmpty) return zones;
  }

  return null;
}
