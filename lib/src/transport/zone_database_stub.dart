/// No host tz database: the web worker uses its bundled copy alone.
///
/// Internal to the package. Nothing here is exported.
library;

import 'package:dart_monty/src/transport/zone_database.dart' show ZoneDatabase;

/// The host lookup where no host database exists.
ZoneDatabase platformZoneDatabase() => const _ZoneDatabaseStub();

/// The host lookup that always defers to the bundled zone list.
final class _ZoneDatabaseStub implements ZoneDatabase {
  const _ZoneDatabaseStub();

  /// Always null: the bundled zone list decides.
  @override
  bool? hostZoneKnown(String _) => null;
}
