/// The host zoneinfo scanner where no filesystem exists: every operation
/// refuses.
///
/// Internal to the package. Nothing here is exported.
library;

import 'package:dart_monty/src/transport/zone_database_scanner.dart'
    show ZoneDatabaseScanner;

/// Refuses: scanning a host directory needs dart:io.
ZoneDatabaseScanner platformZoneDatabaseScanner() =>
    const _ZoneDatabaseScannerStub();

/// The scanner that never scans.
final class _ZoneDatabaseScannerStub implements ZoneDatabaseScanner {
  const _ZoneDatabaseScannerStub();

  @override
  Map<String, String> zoneFilesUnder(String _) =>
      throw UnsupportedError('Host zone database scanning requires dart:io.');

  @override
  bool? zoneKnownIn(Map<String, String>? _, String _) =>
      throw UnsupportedError('Host zone database scanning requires dart:io.');
}
