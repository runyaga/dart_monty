/// The portable browser mount differential records.
///
/// The records come from the pinned upstream monty observations. Only the
/// records a browser can run are returned; the native-host-only control stays
/// out. A malformed record fails the load instead of passing unnoticed.
library;

import '_browser_mount_c2_oracle.g.dart';

/// The fields every record carries.
const _requiredFields = <String>['id', 'expected', 'mounts', 'feeds', 'seeds'];

/// The operations a record's feeds may name.
const _knownOperations = <String>{
  'run',
  'start',
  'resume',
  'close-root',
  'source-inspect',
};

/// The control of a record the browser cannot run.
const _nativeHostOnly = 'native-host-only';

/// Returns the portable records of the browser mount differential suite.
///
/// The records arrive in the order the generator wrote them. A record that
/// names another case, that misses a field, that repeats an identifier, that
/// names an unknown operation or that holds no expected observation raises a
/// [StateError].
Iterable<Map<String, Object?>> portableBrowserMountRecords() {
  final portable = <Map<String, Object?>>[];
  final identifiers = <String>{};
  for (final entry in browserMountC2OracleRecords.entries) {
    final record = entry.value;
    if (record is! Map<String, Object?>) {
      throw StateError(
        'the browser mount record ${entry.key} is not a map',
      );
    }
    final id = _recordId(entry.key, record);
    if (!identifiers.add(id)) {
      throw StateError('the browser mount record $id appears twice');
    }
    for (final field in _requiredFields) {
      if (!record.containsKey(field)) {
        throw StateError('the browser mount record $id holds no $field');
      }
    }
    _checkFeeds(id, record['feeds']);
    _checkExpected(id, record['expected']);
    if (record['control'] == _nativeHostOnly) {
      continue;
    }
    portable.add(record);
  }

  return portable;
}

/// Returns the identifier a record carries.
String _recordId(String key, Map<String, Object?> record) {
  final id = record['id'];
  if (id is! String) {
    throw StateError('the browser mount record $key holds no identifier');
  }
  if (id != key) {
    throw StateError(
      'the browser mount record $key names the case $id',
    );
  }

  return id;
}

/// Rejects a feed operation the browser replay does not implement.
void _checkFeeds(String id, Object? feeds) {
  if (feeds is! List<Object?>) {
    throw StateError('the browser mount record $id holds no feed list');
  }
  for (final feed in feeds) {
    if (feed is! Map<String, Object?>) {
      throw StateError('the browser mount record $id holds a malformed feed');
    }
    final operation = feed['operation'];
    if (operation is! String || !_knownOperations.contains(operation)) {
      throw StateError(
        'the browser mount record $id names the unknown operation $operation',
      );
    }
  }
}

/// Rejects a record that holds no expected observation.
void _checkExpected(String id, Object? expected) {
  if (expected is! Map<String, Object?>) {
    throw StateError(
      'the browser mount record $id holds no expected observation',
    );
  }
  if (expected['observations'] is! List<Object?>) {
    throw StateError(
      'the browser mount record $id holds no expected observation list',
    );
  }
}
