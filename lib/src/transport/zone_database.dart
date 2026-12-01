/// The host's own tz database, where the worker reads one: the zoneinfo
/// directory a native worker's jiff prefers over its bundled copy.
///
/// The platform selection lives here: the stub by default, the native target
/// with `dart.library.io`.
///
/// Internal to the package. Nothing here is exported.
library;

export 'zone_database_stub.dart' if (dart.library.io) 'zone_database_io.dart';

/// Whether the host's tz database resolves a zone name.
abstract interface class ZoneDatabase {
  /// Whether the host's zoneinfo directory resolves [name] as jiff does:
  /// matched ignoring ASCII case against the files under it (not in its
  /// top-level `posix` and `right` directories), and a file whose TZif
  /// structure is whole. Null when there is no such directory (the web, or a
  /// host without one), so the bundled list decides.
  bool? hostZoneKnown(String name);
}
