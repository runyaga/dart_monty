/// The host's zoneinfo directory, read on a native host: the files under it
/// and the zone names they resolve.
///
/// The platform selection lives here: the stub by default, the native target
/// with `dart.library.io`.
///
/// Internal to the package. Nothing here is exported.
library;

export 'zone_database_scanner_stub.dart'
    if (dart.library.io) 'zone_database_scanner_io.dart';

/// Reads a host zoneinfo directory and resolves zone names against it.
abstract interface class ZoneDatabaseScanner {
  /// Every file under [root], by its name relative to [root] in lower case.
  Map<String, String> zoneFilesUnder(String root);

  /// Whether [zones] (from [zoneFilesUnder]) resolve [name], or null when
  /// there is no index.
  bool? zoneKnownIn(Map<String, String>? zones, String name);
}
