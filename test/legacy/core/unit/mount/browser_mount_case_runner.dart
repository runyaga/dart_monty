/// The replay of one upstream browser mount record through a real session.
///
/// The helper builds the sources and the mounts a record names, runs its
/// feeds in one session, and compares every observation with the record. The
/// helper owns the mounts and the sources it builds and closes them after the
/// replay; the caller owns the session.
library;

import 'dart:async';

import 'package:dart_monty/dart_monty.dart';

import 'browser_mount_case_construction.dart';

/// The token the upstream records use for a host directory.
const _hostToken = '<HOST>';

/// The default memory usage limit of a mount of this package, in bytes.
///
/// The upstream default is half this size, so a record that leaves the
/// budget out is compared against the default of this package.
// Divergence: C-16: The default memory usage limit is 100000000 bytes, where upstream's default is 50000000 bytes (upstream crates/monty-python/src/mount.rs:84 at 1.3.0)

/// The largest number of suspensions one resumed feed may make.
const _suspensionLimit = 1000;

/// The request timeout a record's pool carries.
///
/// The caller builds the pool, so the caller reads the timeout here. A
/// record that names none needs no timeout.
Duration? browserMountPoolRequestTimeout(Map<String, Object?> record) {
  final pool = record['pool'];
  if (pool is! Map<String, Object?>) {
    return null;
  }
  final seconds = pool['request_timeout'];
  if (seconds is! num) {
    return null;
  }

  return Duration(microseconds: (seconds * 1000000).round());
}

/// Replays one record through [session] and compares it with the record.
///
/// The verdict is `{'matched': true}` when every observation agrees with the
/// record, and `{'matched': false, 'differences': [...]}` otherwise. Every
/// difference names the case and the feed it belongs to.
Future<Map<String, Object?>> runBrowserMountCase(
  MontySession session,
  Map<String, Object?> record,
) async {
  final id = record['id']! as String;
  final expected = record['expected']! as Map<String, Object?>;
  final differences = <String>[];
  final sources = browserMountSources(record);
  final mounts = <MountDir>[];
  try {
    final failure = _openMounts(record, sources, mounts);
    if (failure != null) {
      differences.addAll(
        _constructionDifferences(id, record, expected, failure),
      );

      return _verdict(differences);
    }
    if (record['expectConstructionError'] == true) {
      differences.add(
        '$id: the construction succeeded, the record expects a failure',
      );

      return _verdict(differences);
    }
    differences.addAll(
      _configurationDifferences(id, expected, mounts),
    );
    final observations = await _replayFeeds(
      session,
      id,
      record,
      mounts,
      sources,
    );
    differences
      ..addAll(_observationDifferences(id, expected, observations, mounts))
      ..addAll(_extraDifferences(id, record, expected, mounts, sources));

    return _verdict(differences);
  } finally {
    for (final mount in mounts) {
      mount.close();
    }
    for (final source in sources) {
      source.close();
    }
  }
}

/// The verdict of a replay.
Map<String, Object?> _verdict(List<String> differences) {
  if (differences.isEmpty) {
    return <String, Object?>{'matched': true};
  }

  return <String, Object?>{
    'matched': false,
    'differences': differences,
  };
}

/// Opens the mounts a record names, and returns the error that stopped it.
Object? _openMounts(
  Map<String, Object?> record,
  List<DirectorySource> sources,
  List<MountDir> mounts,
) {
  for (final spec in _maps(record['mounts'])) {
    final source = sources[spec['source']! as int];
    try {
      mounts.add(_mount(source, spec));
    } on Object catch (error) {
      return error;
    }
  }

  return null;
}

/// Opens one mount over [source], with the arguments the record names.
MountDir _mount(DirectorySource source, Map<String, Object?> spec) {
  final virtualPath = spec['virtualPath']! as String;
  final mode = spec['mode'] as String? ?? 'overlay';
  final writeBytesLimit = spec['writeBytesLimit'] as int?;
  final memoryUsageLimit = spec['memoryUsageLimit'] as int?;
  if (writeBytesLimit == null && memoryUsageLimit == null) {
    return MountDir.fromSource(
      source: source,
      virtualPath: virtualPath,
      mode: mode,
    );
  }
  if (memoryUsageLimit == null) {
    return MountDir.fromSource(
      source: source,
      virtualPath: virtualPath,
      mode: mode,
      writeBytesLimit: writeBytesLimit,
    );
  }

  return MountDir.fromSource(
    source: source,
    virtualPath: virtualPath,
    mode: mode,
    writeBytesLimit: writeBytesLimit,
    memoryUsageLimit: memoryUsageLimit,
  );
}

/// The differences between the construction the record refuses and this one.
List<String> _constructionDifferences(
  String id,
  Map<String, Object?> record,
  Map<String, Object?> expected,
  Object error,
) {
  final upstream = expected['construction'];
  final contract = record['constructionContract'];
  if (upstream is! Map<String, Object?> || contract is! Map<String, Object?>) {
    final refusal =
        '$id: the construction failed with $error, '
        'the record expects no failure';

    return <String>[refusal];
  }
  final differences = <String>[];
  final errorClass = error.runtimeType.toString();
  if (errorClass != contract['dart']) {
    differences.add(
      '$id construction: error class $errorClass != ${contract['dart']}',
    );
  }
  final message = _errorMessage(error);
  if (message != upstream['message']) {
    differences.add(
      '$id construction: message $message != ${upstream['message']}',
    );
  }

  return differences;
}

/// The message of a raised error.
Object? _errorMessage(Object error) => switch (error) {
  final RangeError error => error.message,
  final ArgumentError error => error.message,
  _ => null,
};

/// The differences between the mounts the record names and the ones opened.
List<String> _configurationDifferences(
  String id,
  Map<String, Object?> expected,
  List<MountDir> mounts,
) {
  final differences = <String>[];
  final upstream = _mapsOrEmpty(expected['mounts']);
  for (
    var index = 0;
    index < upstream.length && index < mounts.length;
    index++
  ) {
    final fields = upstream[index];
    final mount = mounts[index];
    final label = '$id mount $index';
    if (fields['virtualPath'] != mount.virtualPath) {
      differences.add(
        '$label: virtual path ${mount.virtualPath} != ${fields['virtualPath']}',
      );
    }
    if (fields['mode'] != mount.mode) {
      differences.add('$label: mode ${mount.mode} != ${fields['mode']}');
    }
  }

  return differences;
}

/// Runs the feeds of a record and returns what each of them observed.
Future<List<Map<String, Object?>>> _replayFeeds(
  MontySession session,
  String id,
  Map<String, Object?> record,
  List<MountDir> mounts,
  List<DirectorySource> sources,
) async {
  final feeds = _maps(record['feeds']);
  final observations = <Map<String, Object?>>[];
  MontySnapshot? pending;
  for (var index = 0; index < feeds.length; index++) {
    final feed = feeds[index];
    final operation = feed['operation']! as String;
    final recorder = _FallbackRecorder();
    final observation = <String, Object?>{'operation': operation};
    switch (operation) {
      case 'run':
        observation.addAll(
          await _runObservation(session, feed, mounts, recorder),
        );
      case 'start':
        final started = await _startFeed(session, feed, mounts, recorder);
        pending = started;
        observation['suspension'] = _describeSnapshot(started);
      case 'resume':
        observation['value'] = _canonical(
          await _driveSnapshot(pending, id, index),
        );
      case 'close-root':
        observation['closed'] = await _closeRoot(session, mounts);
      case 'source-inspect':
        observation['inspected'] = true;
      default:
        throw StateError(
          '$id feed $index: the operation $operation is not supported',
        );
    }
    observation['fallbackCalls'] = recorder.calls;
    observation['sourceContents'] = _sourceContents(sources);
    observations.add(observation);
  }

  return observations;
}

/// Runs one feed and returns what it answered.
Future<Map<String, Object?>> _runObservation(
  MontySession session,
  Map<String, Object?> feed,
  List<MountDir> mounts,
  _FallbackRecorder recorder,
) async {
  try {
    final value = await session.feedRun(
      feed['code']! as String,
      inputs: _inputs(feed),
      mount: mounts.isEmpty ? null : mounts,
      os: recorder.call,
      cwd: feed['cwd'] as String?,
    );

    return <String, Object?>{'value': _canonical(value)};
  } on MontyError catch (error) {
    return <String, Object?>{'exception': _exceptionFields(error)};
  }
}

/// Starts one feed and returns the snapshot it suspended on.
Future<MontySnapshot> _startFeed(
  MontySession session,
  Map<String, Object?> feed,
  List<MountDir> mounts,
  _FallbackRecorder recorder,
) {
  return session.feedStart(
    feed['code']! as String,
    inputs: _inputs(feed),
    mount: mounts.isEmpty ? null : mounts,
    os: recorder.call,
    cwd: feed['cwd'] as String?,
  );
}

/// Drives a suspended feed to its end and returns the value it holds.
Future<MontyValue> _driveSnapshot(
  MontySnapshot? snapshot,
  String id,
  int index,
) async {
  if (snapshot == null) {
    throw StateError('$id feed $index: no feed is suspended to resume');
  }
  var pending = snapshot;
  var suspensions = 0;
  while (pending is! MontyComplete) {
    suspensions++;
    if (suspensions > _suspensionLimit) {
      throw StateError(
        '$id feed $index: the feed suspended more than '
        '$_suspensionLimit times',
      );
    }
    pending = switch (pending) {
      final FunctionSnapshot call => await call.resumeAuto(),
      final NameLookupSnapshot lookup =>
        lookup.objectId == null
            ? await lookup.resume()
            : await lookup.resumeAuto(),
      _ => throw StateError(
        '$id feed $index: the snapshot $pending is not a suspension',
      ),
    };
  }

  return pending.output;
}

/// Closes the last mount of a record, or the session when it names none.
Future<String> _closeRoot(MontySession session, List<MountDir> mounts) async {
  if (mounts.isEmpty) {
    await session.close();

    return 'session';
  }
  mounts.last.close();

  return 'mount';
}

/// The inputs a feed names, as the values the session takes.
Map<String, MontyValue>? _inputs(Map<String, Object?> feed) {
  final inputs = feed['inputs'];
  if (inputs is! Map<String, Object?>) {
    return null;
  }

  return <String, MontyValue>{
    for (final entry in inputs.entries)
      entry.key: MontyString(entry.value! as String),
  };
}

/// The description of a suspension, as the upstream records hold it.
Map<String, Object?> _describeSnapshot(MontySnapshot snapshot) {
  if (snapshot is MontyComplete) {
    return <String, Object?>{
      'type': 'MontyComplete',
      'value': _canonical(snapshot.output),
    };
  }
  if (snapshot is FunctionSnapshot) {
    return <String, Object?>{
      'type': 'FunctionSnapshot',
      'name': snapshot.functionName,
      'isOsFunction': snapshot.isOsFunction,
      'args': snapshot.args.map(_canonical).toList(),
      'kwargs': <String, Object?>{
        for (final entry in snapshot.kwargs.entries)
          entry.key: _canonical(entry.value),
      },
    };
  }

  return <String, Object?>{'type': snapshot.runtimeType.toString()};
}

/// The fields of a raised error, as the upstream records hold them.
Map<String, Object?> _exceptionFields(Object error) {
  if (error is MontyError) {
    final exception = error.exception;
    final fields = <String, Object?>{
      'errorClass': error.runtimeType.toString(),
      'type': exception.excType,
      'message': exception.message ?? '',
    };
    if (exception.attributes.isNotEmpty) {
      fields['payload'] = <String, Object?>{
        for (final entry in exception.attributes.entries)
          entry.key: _canonical(entry.value),
      };
    }

    return fields;
  }

  return <String, Object?>{
    'errorClass': error.runtimeType.toString(),
    'type': error.runtimeType.toString(),
    'message': '$error',
  };
}

/// The differences between the observations of the record and this replay.
List<String> _observationDifferences(
  String id,
  Map<String, Object?> expected,
  List<Map<String, Object?>> observations,
  List<MountDir> mounts,
) {
  final differences = <String>[];
  final upstream = _maps(expected['observations']);
  if (upstream.length != observations.length) {
    differences.add(
      '$id: ${observations.length} observations, the record holds '
      '${upstream.length}',
    );
  }
  for (
    var index = 0;
    index < upstream.length && index < observations.length;
    index++
  ) {
    final difference = _observationDifference(
      _normalizedObservation(upstream[index], mounts),
      observations[index],
      '$id feed $index',
    );
    if (difference != null) {
      differences.add(difference);
    }
  }

  return differences;
}

/// The difference between the observation of the record and this one.
String? _observationDifference(
  Map<String, Object?> expected,
  Map<String, Object?> actual,
  String label,
) {
  final differences = <String>[];
  for (final key in <String>{...expected.keys, ...actual.keys}) {
    if (!expected.containsKey(key)) {
      differences.add('$label: $key is missing from the record');
      continue;
    }
    if (!actual.containsKey(key)) {
      differences.add('$label: $key is missing from the observation');
      continue;
    }
    final difference = _fieldDifference(
      expected[key],
      actual[key],
      '$label $key',
    );
    if (difference != null) {
      differences.add(difference);
    }
  }
  if (differences.isEmpty) {
    return null;
  }

  return differences.join('\n');
}

/// Exception fields and host-dependent listing values use their own comparison.
String? _fieldDifference(Object? expected, Object? actual, String label) {
  if (label.endsWith('exception') &&
      expected is Map<String, Object?> &&
      actual is Map<String, Object?>) {
    return _exceptionDifference(expected, actual, label);
  }

  if (label.startsWith('listing.ordering feed ') &&
      label.endsWith(' value') &&
      expected is List &&
      actual is List) {
    return _firstDifference(
      [...expected]..sort(),
      [...actual]..sort(),
      label,
    );
  }
  return _firstDifference(expected, actual, label);
}

/// Runtime exceptions compare their wrapper class, Python type and message.
String? _exceptionDifference(
  Map<String, Object?> expected,
  Map<String, Object?> actual,
  String label,
) {
  final differences = <String>[];
  if (expected['errorClass'] != actual['errorClass']) {
    differences.add(
      '$label errorClass: ${actual['errorClass']} != '
      '${expected['errorClass']}',
    );
  }
  for (final key in const <String>['type', 'message', 'payload']) {
    final difference = _firstDifference(
      expected[key],
      actual[key],
      '$label $key',
    );
    if (difference != null) {
      differences.add(difference);
    }
  }
  if (differences.isEmpty) {
    return null;
  }

  return differences.join('\n');
}

/// The observation of the record, with the host tokens replaced.
///
/// Upstream names the host roots where a source mount has none, so the
/// tokens stand for the virtual paths of the mounts.
Map<String, Object?> _normalizedObservation(
  Map<String, Object?> observation,
  List<MountDir> mounts,
) {
  final exception = observation['exception'];
  if (exception is! Map<String, Object?>) {
    return observation;
  }
  final message = exception['message'];
  if (message is! String) {
    return observation;
  }

  return <String, Object?>{
    ...observation,
    'exception': <String, Object?>{
      ...exception,
      // Source admission exposes Python ValueError through the public wrapper.
      'errorClass': exception['errorClass'] == 'ValueError'
          ? 'MontyRuntimeError'
          : exception['errorClass'],
      'message': _hostTokens(message, mounts),
    },
  };
}

/// The message with the host tokens replaced by the virtual paths.
///
/// The first token names the mount that is added, the second the mount that
/// is already there.
String _hostTokens(String message, List<MountDir> mounts) {
  if (!message.contains(_hostToken)) {
    return message;
  }
  final added = mounts.length > 1 ? mounts[1].virtualPath : null;
  final existing = mounts.isEmpty ? null : mounts[0].virtualPath;
  final result = message.replaceFirst(_hostToken, added ?? existing ?? '');
  if (added == null || existing == null) {
    return result;
  }

  return result.replaceFirst(_hostToken, existing);
}

/// The differences between the extra observations of the record and this one.
List<String> _extraDifferences(
  String id,
  Map<String, Object?> record,
  Map<String, Object?> expected,
  List<MountDir> mounts,
  List<DirectorySource> sources,
) {
  final wanted = (record['records'] as List<Object?>? ?? const <Object?>[])
      .cast<String>();
  if (wanted.isEmpty) {
    return <String>[];
  }
  final upstream = expected['records'];
  if (upstream is! Map<String, Object?>) {
    return <String>['$id: the record holds no extra observation'];
  }
  final mount = mounts.isEmpty ? null : mounts.first;
  final actual = <String, Object?>{
    if (wanted.contains('mountVirtualPath') && mount != null)
      'mountVirtualPath': mount.virtualPath,
    if (wanted.contains('mountMode') && mount != null) 'mountMode': mount.mode,
    if (wanted.contains('sourceContents'))
      'sourceContents': _sourceContents(sources),
  };
  final difference = _firstDifference(
    _normalizedRecords(upstream),
    actual,
    '$id records',
  );
  if (difference == null) {
    return <String>[];
  }

  return <String>[difference];
}

/// The extra observations that remain publicly readable.
Map<String, Object?> _normalizedRecords(Map<String, Object?> upstream) =>
    Map<String, Object?>.of(upstream)
      ..remove('mountWriteBytesLimit')
      ..remove('mountMemoryUsageLimit');

/// The contents of the sources, as the upstream records hold them.
List<Map<String, Object?>> _sourceContents(List<DirectorySource> sources) {
  return <Map<String, Object?>>[
    for (final source in sources) _sourceContent(source),
  ];
}

/// The contents of one source: its files and its directories.
Map<String, Object?> _sourceContent(DirectorySource source) {
  final snapshot = source.tree();

  return <String, Object?>{
    'files': <String, Object?>{
      for (final entry in snapshot.files.entries)
        entry.key: entry.value.toList(),
    },
    'directories':
        (snapshot.directories.where((path) => path.isNotEmpty).toList()
          ..sort()),
  };
}

/// The first path where two observations differ.
String? _firstDifference(Object? expected, Object? actual, String label) {
  if (expected is Map<String, Object?> && actual is Map<String, Object?>) {
    for (final key in <String>{...expected.keys, ...actual.keys}) {
      if (!expected.containsKey(key)) {
        return '$label: $key is missing from the record';
      }
      if (!actual.containsKey(key)) {
        return '$label: $key is missing from the observation';
      }
      final difference = _firstDifference(
        expected[key],
        actual[key],
        '$label $key',
      );
      if (difference != null) {
        return difference;
      }
    }

    return null;
  }
  if (expected is List<Object?> && actual is List<Object?>) {
    if (expected.length != actual.length) {
      return '$label: ${actual.length} entries, the record holds '
          '${expected.length}';
    }
    for (var index = 0; index < expected.length; index++) {
      final difference = _firstDifference(
        expected[index],
        actual[index],
        '$label[$index]',
      );
      if (difference != null) {
        return difference;
      }
    }

    return null;
  }
  if (!_sameValue(expected, actual)) {
    return '$label: ${_describe(actual)} != ${_describe(expected)}';
  }

  return null;
}

/// Whether a recorded value and an observed value agree.
bool _sameValue(Object? expected, Object? actual) {
  if (expected is List<Object?> && actual is List<Object?>) {
    if (expected.length != actual.length) {
      return false;
    }
    for (var index = 0; index < expected.length; index++) {
      if (!_sameValue(expected[index], actual[index])) {
        return false;
      }
    }

    return true;
  }
  if (expected is Map<String, Object?> && actual is Map<String, Object?>) {
    if (expected.length != actual.length) {
      return false;
    }
    for (final key in expected.keys) {
      if (!actual.containsKey(key)) {
        return false;
      }
      if (!_sameValue(expected[key], actual[key])) {
        return false;
      }
    }

    return true;
  }

  return expected == actual;
}

/// The upstream shape of one observed value.
Object? _canonical(Object? value) {
  if (value is MontyNone) {
    return null;
  }
  if (value is MontyString) {
    return value.value;
  }
  if (value is MontyBytes) {
    return value.value.toList();
  }
  if (value is MontyInt) {
    return value.value;
  }
  if (value is MontyBool) {
    return value.value;
  }
  if (value is MontyFloat) {
    return value.value;
  }
  if (value is MontyList) {
    return value.items.map(_canonical).toList();
  }
  if (value is MontyTuple) {
    return value.items.map(_canonical).toList();
  }
  if (value is MontySet) {
    final items = value.items.map(_canonical).toList()
      ..sort((left, right) => '$left'.compareTo('$right'));

    return items;
  }
  if (value is MontyDict) {
    return <String, Object?>{
      for (final (key, item) in value.pairs)
        '${_canonical(key)}': _canonical(item),
    };
  }
  if (value is MontyNamedTuple) {
    return <String, Object?>{
      for (var index = 0; index < value.fieldNames.length; index++)
        value.fieldNames[index]: _canonical(value.items[index]),
    };
  }
  if (value is MontyPath) {
    return value.value;
  }

  return value;
}

/// A readable form of a value, for a failure message.
String _describe(Object? value) {
  if (value is List<Object?>) {
    return '[${value.map(_describe).join(', ')}]';
  }
  if (value is Map<String, Object?>) {
    final entries = value.entries.map(
      (entry) =>
          '${entry.key}: '
          '${_describe(entry.value)}',
    );

    return '{${entries.join(', ')}}';
  }

  return '$value';
}

/// The maps one record field holds.
List<Map<String, Object?>> _maps(Object? value) =>
    (value! as List<Object?>).cast<Map<String, Object?>>();

/// The maps one record field holds, or none when the field is absent.
List<Map<String, Object?>> _mapsOrEmpty(Object? value) => value is List<Object?>
    ? value.cast<Map<String, Object?>>()
    : <Map<String, Object?>>[];

/// The OS calls one feed made that no mount covered.
///
/// The recorder declines every call, as upstream's recorder does, so the
/// sandbox raises the default it raises for a call no host answered.
final class _FallbackRecorder {
  /// The calls the feed made, in order.
  final List<Map<String, Object?>> calls = <Map<String, Object?>>[];

  /// Records the call and declines it.
  FutureOr<MontyValue> call(
    String name,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    calls.add(<String, Object?>{
      'name': name,
      'args': args.map(_canonical).toList(),
      'kwargs': <String, Object?>{
        for (final entry in kwargs.entries) entry.key: _canonical(entry.value),
      },
    });

    throw const OsCallNotHandledException();
  }
}
