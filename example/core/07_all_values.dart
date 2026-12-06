// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 07: MontyValue: selected value types
//
// MontyValue is a sealed class: a feed's result is one of its subtypes,
// so a switch over it can be exhaustive.
//
//  Scalars:     MontyNone, MontyBool, MontyInt, MontyBigInt, MontyFloat,
//               MontyString, MontyBytes, MontyEllipsis, MontyNotImplemented
//  Collections: MontyList, MontyTuple, MontyDict, MontySet, MontyFrozenSet
//  Datetime:    MontyDate, MontyDateTime, MontyTime, MontyTimeDelta,
//               MontyTimeZone
//  Structured:  MontyPath, MontyNamedTuple, MontyExceptionValue,
//               MontyFileHandle (example 14), MontyClassProxy (example 10),
//               MontyStdTypeProxy
//
// Covers: 23 selected subtypes, dartValue, eight fromDart input types and
//         values as inputs. The subtype list above is not exhaustive.
//
// feedRun returns the value of the last expression as a MontyValue, or
// MontyNone() when the code ends in a statement. Most value examples below
// check which subtype arrives. Printing a value directly shows its wrapper
// form, such as MontyString(a) or MontyPath(/usr/bin). dartValue gives the
// Dart value.
//
// The interpreter provides the builtins and the datetime, pathlib and
// collections modules used here. No host function registration is needed.
//
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Docs: https://runyaga.github.io/dart_monty/concepts/values.html#convert-data-and-inspect-results
// Run: dart run example/core/07_all_values.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      await _scalars(session);
      await _collections(session);
      await _datetimes(session);
      await _structured(session);
      await _fromDart(session);
    }),
  );
}

Future<void> _scalars(MontySession session) async {
  print('\n── scalars ──');

  final none = await session.feedRun('None');
  print('None: dartValue=${none.dartValue}');
  if (none is! MontyNone) {
    throw StateError('unexpected result: None');
  }

  final yes = switch (await session.feedRun('True')) {
    MontyBool(:final value) => value,
    final other => throw StateError('expected a bool, got $other'),
  };
  print('True: $yes');

  final intValue = switch (await session.feedRun('2 ** 32')) {
    MontyInt(:final value) => value,
    final other => throw StateError('expected an int, got $other'),
  };
  print('2**32: $intValue');
  if (intValue != 4294967296) {
    throw StateError('unexpected result: 2**32');
  }

  // Integers with magnitude beyond 2^53 arrive as MontyBigInt.
  final big = switch (await session.feedRun('2 ** 100')) {
    MontyBigInt(:final value) => value,
    final other => throw StateError('expected a big int, got $other'),
  };
  print('2**100: $big');
  if (big != BigInt.two.pow(100)) {
    throw StateError('unexpected result: 2**100');
  }

  // NaN and the infinities survive the trip.
  for (final expr in ['3.14', 'float("nan")', 'float("inf")', '-1e400']) {
    final floatValue = switch (await session.feedRun(expr)) {
      MontyFloat(:final value) => value,
      final other => throw StateError('expected a float, got $other'),
    };
    print('$expr -> $floatValue');
  }

  final str = switch (await session.feedRun('"héllo 世界"')) {
    MontyString(:final value) => value,
    final other => throw StateError('expected a string, got $other'),
  };
  print('str: $str');
  if (str != 'héllo 世界') {
    throw StateError('unexpected result: unicode');
  }

  final bytes = switch (await session.feedRun('b"hello"')) {
    MontyBytes(:final value) => value,
    final other => throw StateError('expected bytes, got $other'),
  };
  // The payload is a Uint8List, printed here as [104, 101, 108, 108, 111].
  print('bytes: $bytes (len=${bytes.length})');

  if (await session.feedRun('...') is! MontyEllipsis) {
    throw StateError('unexpected result: Ellipsis');
  }
  if (await session.feedRun('NotImplemented') is! MontyNotImplemented) {
    throw StateError('unexpected result: NI');
  }
}

Future<void> _collections(MontySession session) async {
  print('\n── collections ──');

  final list = switch (await session.feedRun('[1, "two", 3.0, None]')) {
    MontyList(:final items) => items,
    final other => throw StateError('expected a list, got $other'),
  };
  print('list: ${[for (final item in list) item.dartValue]}');

  final tuple = switch (await session.feedRun('(1, 2, 3)')) {
    MontyTuple(:final items) => items,
    final other => throw StateError('expected a tuple, got $other'),
  };
  print('tuple: ${[for (final item in tuple) item.dartValue]}');

  // A dict is insertion-ordered (key, value) pairs. Keys may be any
  // hashable value, not only strings.
  final dictPairs = switch (await session.feedRun('{"a": 1, 2: [2, 3]}')) {
    MontyDict(:final pairs) => pairs,
    final other => throw StateError('expected a dict, got $other'),
  };
  for (final (key, value) in dictPairs) {
    print('dict: $key -> ${value.dartValue}');
  }
  if (dictPairs.length != 2) {
    throw StateError('unexpected result: dict pairs');
  }

  final set = switch (await session.feedRun('{1, 2, 3, 2, 1}')) {
    MontySet(:final items) => items,
    final other => throw StateError('expected a set, got $other'),
  };
  print('set: ${set.length} unique');
  if (set.length != 3) {
    throw StateError('unexpected result: set');
  }

  final frozenSet = switch (await session.feedRun('frozenset({4, 5, 6})')) {
    MontyFrozenSet(:final items) => items,
    final other => throw StateError('expected a frozenset, got $other'),
  };
  // Prints the contents. Their order is not guaranteed.
  print('frozenset: ${{for (final item in frozenSet) item.dartValue}}');

  // dartValue converts nested collections to plain Dart.
  final nested = await session.feedRun('{"x": [1, {"y": True}]}');
  print('nested dartValue: ${nested.dartValue}');
}

Future<void> _datetimes(MontySession session) async {
  print('\n── datetimes ──');
  // Imports and definitions remain available to later feeds in this session.
  await session.feedRun('import datetime');

  final date = switch (await session.feedRun('datetime.date(2024, 6, 15)')) {
    final MontyDate v => v,
    final other => throw StateError('expected MontyDate, got $other'),
  };
  print('date: ${date.year}-${date.month}-${date.day}');
  if (date != const MontyDate(year: 2024, month: 6, day: 15)) {
    throw StateError('unexpected result: date');
  }

  final dateTime = switch (await session.feedRun(
    'datetime.datetime(2024, 6, 15, 12, 30)',
  )) {
    final MontyDateTime v => v,
    final other => throw StateError('expected MontyDateTime, got $other'),
  };
  // A naive datetime has offsetSeconds == null. UTC has offsetSeconds == 0.
  print('datetime: $dateTime (naive: offsetSeconds=${dateTime.offsetSeconds})');

  final utc = switch (await session.feedRun(
    'datetime.datetime(2024, 6, 15, tzinfo=datetime.timezone.utc)',
  )) {
    final MontyDateTime v => v,
    final other => throw StateError('expected MontyDateTime, got $other'),
  };
  print('aware datetime: offsetSeconds=${utc.offsetSeconds}');
  if (utc.offsetSeconds != 0) {
    throw StateError('unexpected result: utc offset');
  }

  final time = switch (await session.feedRun('datetime.time(13, 45, 7)')) {
    final MontyTime v => v,
    final other => throw StateError('expected MontyTime, got $other'),
  };
  print('time: ${time.hour}:${time.minute}:${time.second}');

  final timeDelta = switch (await session.feedRun(
    'datetime.timedelta(days=2, hours=3)',
  )) {
    final MontyTimeDelta v => v,
    final other => throw StateError('expected MontyTimeDelta, got $other'),
  };
  print('timedelta: days=${timeDelta.days} seconds=${timeDelta.seconds}');
  if (!(timeDelta.days == 2 && timeDelta.seconds == 3 * 3600)) {
    throw StateError('unexpected result: timedelta');
  }

  final timeZone = switch (await session.feedRun('datetime.timezone.utc')) {
    final MontyTimeZone v => v,
    final other => throw StateError('expected MontyTimeZone, got $other'),
  };
  print('timezone: offsetSeconds=${timeZone.offsetSeconds}');
}

Future<void> _structured(MontySession session) async {
  print('\n── structured ──');

  // This constructs a path value. It does not open or read /usr/bin.
  final path = await session.feedRun(
    '''
import pathlib
pathlib.Path("/usr/bin")
''',
  );
  print('path: $path');
  if (path != MontyPath('/usr/bin')) {
    throw StateError('unexpected result: path');
  }

  final namedTuple = switch (await session.feedRun('''
from collections import namedtuple
Point = namedtuple("Point", ["x", "y"])
Point(3, 4)
''')) {
    final MontyNamedTuple v => v,
    final other => throw StateError('expected a namedtuple, got $other'),
  };
  print(
    'namedtuple ${namedTuple.typeName}: ${namedTuple.fieldNames} = '
    '${namedTuple.items}',
  );
  if (namedTuple.fieldNames.length != 2) {
    throw StateError('unexpected result: namedtuple');
  }

  // An exception object as a value (not raised).
  final exception = switch (await session.feedRun('ValueError("bad input")')) {
    final MontyExceptionValue v => v,
    final other => throw StateError('expected MontyExceptionValue, got $other'),
  };
  print('exception value: ${exception.excType}: ${exception.message}');
  if (exception.excType != 'ValueError') {
    throw StateError('unexpected result: exception value');
  }

  // Builtin functions and types arrive as proxies.
  final functionProxy = switch (await session.feedRun('len')) {
    final MontyStdTypeProxy v => v,
    final other => throw StateError('expected MontyStdTypeProxy, got $other'),
  };
  final typeProxy = switch (await session.feedRun('int')) {
    final MontyStdTypeProxy v => v,
    final other => throw StateError('expected MontyStdTypeProxy, got $other'),
  };
  print(
    'len: ${functionProxy.kind.name} ${functionProxy.name}; '
    'int: ${typeProxy.kind.name} ${typeProxy.name}',
  );
  if (!(functionProxy.kind == .function && typeProxy.kind == .type)) {
    throw StateError('unexpected result: proxies');
  }
}

Future<void> _fromDart(MontySession session) async {
  print('\n── fromDart and inputs ──');

  // MontyValue.fromDart converts plain Dart data. These inputs map to
  // MontyNone, MontyBool, MontyInt, MontyFloat, MontyString, MontyDateTime,
  // MontyList and MontyDict. The checks compare wrapper equality
  // (back == montyValue), not Dart object identity.
  final values = <String, Object?>{
    'none': null,
    'flag': true,
    'count': 42,
    'ratio': 3.14,
    'name': 'hello',
    'when': DateTime.utc(2024, 6, 15, 12),
    'items': [1, 2, 3],
    'config': {'a': 1},
  };
  for (final MapEntry(:key, :value) in values.entries) {
    final montyValue = MontyValue.fromDart(value);
    // Each converted value goes in as an input and comes back unchanged.
    final back = await session.feedRun(key, inputs: {key: montyValue});
    print(
      '$key: ${montyValue.runtimeType}, '
      'round trip equal: ${back == montyValue}',
    );
    if (back != montyValue) {
      throw StateError('unexpected result: round trip of $key');
    }
  }
}
