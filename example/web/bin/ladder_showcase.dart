/// Ladder Showcase: runs the Python ladder fixtures of the 18 browser tiers
/// (Tiers 1-13 and 15-19) in-browser with visual pass/fail output to the DOM.
/// OS and filesystem Tiers 20-21 are not part of this page.
///
/// Reporting callbacks (`reportResult` and the others): `web/ladder.html`.
/// Fixture sources: `test/legacy/dart_monty/fixtures/python_ladder/` from the
/// package root. The runner copies them to `web/fixtures/`.
///
/// Each fixture has one of six statuses:
/// - **pass**: the value matches the fixture's expectation, or the expected
///   error occurred
/// - **warn**: the value did not satisfy the expectation, or an expected error
///   did not occur
/// - **fail**: an unexpected Python error, a fixture load or parse error, a
///   protocol failure or a caught Dart exception. An uncaught error can abort
///   the run.
/// - **skip**: native-only fixture, or source text matching
///   `\bdel\b|globals\(`, including matches inside comments or strings
/// - **xfail**: a `warn` or `fail` on a fixture marked as an expected failure
/// - **xpass**: an expected-failure fixture that passed
///
/// The headless gate (`tool/test_python_ladder.sh`) accepts every status except
/// **fail**, so an accepted count includes skips and expected failures. The
/// page check in `ladder.html` is stricter: it rejects **fail**, **warn** and
/// **xpass**, and requires the expected number of skips.
///
/// `feedRun` returns the value of the last expression as a `MontyValue`, or
/// `MontyNone()` when the code ends in a statement. `_shape` converts it to the
/// fixtures' JSON form before comparing.
///
/// Build & run, from the package root:
///   bash example/web/run.sh, then open http://localhost:8088/ladder.html
library;

import 'dart:convert';
import 'dart:js_interop';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

@JS('fetch')
external JSPromise<_FetchResponse> _jsFetch(JSString url);

extension type _FetchResponse(JSObject _) implements JSObject {
  external JSPromise<JSString> text();
}

@JS('reportResult')
external void _reportResult(
  JSNumber tier,
  JSNumber id,
  JSString name,
  JSString code,
  JSString status,
  JSString detail,
);

@JS('reportTierHeader')
external void _reportTierHeader(JSString label);

@JS('reportDone')
external void _reportDone(
  JSNumber passed,
  JSNumber warned,
  JSNumber failed,
  JSNumber total,
  JSNumber skipped,
  JSNumber xfailed,
  JSNumber xpassed,
);

@JS('reportInit')
external void _reportInit(JSBoolean ok, JSString message);

const List<({String file, String label})> _tiers = [
  (file: 'fixtures/tier_01_expressions.json', label: 'Tier 1: Expressions'),
  (file: 'fixtures/tier_02_variables.json', label: 'Tier 2: Variables'),
  (file: 'fixtures/tier_03_control_flow.json', label: 'Tier 3: Control Flow'),
  (file: 'fixtures/tier_04_functions.json', label: 'Tier 4: Functions'),
  (file: 'fixtures/tier_05_errors.json', label: 'Tier 5: Errors'),
  (
    file: 'fixtures/tier_06_external_fns.json',
    label: 'Tier 6: External Functions',
  ),
  (file: 'fixtures/tier_07_advanced.json', label: 'Tier 7: Advanced'),
  (file: 'fixtures/tier_08_kwargs.json', label: 'Tier 8: Kwargs'),
  (file: 'fixtures/tier_09_exceptions.json', label: 'Tier 9: Exceptions'),
  (file: 'fixtures/tier_10_math_module.json', label: 'Tier 10: Math Module'),
  (file: 'fixtures/tier_11_re_module.json', label: 'Tier 11: Regex (re)'),
  (
    file: 'fixtures/tier_12_monty_008_features.json',
    label: 'Tier 12: Monty 0.0.8 Features',
  ),
  (file: 'fixtures/tier_13_async.json', label: 'Tier 13: Async'),
  (file: 'fixtures/tier_15_script_name.json', label: 'Tier 15: Script Name'),
  (
    file: 'fixtures/tier_16_memory_growth.json',
    label: 'Tier 16: Memory Growth',
  ),
  (file: 'fixtures/tier_17_json_module.json', label: 'Tier 17: JSON Module'),
  (
    file: 'fixtures/tier_18_datetime_module.json',
    label: 'Tier 18: Datetime Module',
  ),
  (
    file: 'fixtures/tier_19_lifecycle_errors.json',
    label: 'Tier 19: Lifecycle Errors',
  ),
];

/// The tier number in a fixture file name, such as 15 in `tier_15_...json`.
/// It differs from the list position because Tier 14 has no file.
int _tierNumber(String file) =>
    int.parse(RegExp(r'tier_(\d+)_').firstMatch(file)!.group(1)!);

final _unsupportedPattern = RegExp(r'\bdel\b|globals\(');

/// A failure to fetch a fixture file.
final class _FixtureLoadException implements Exception {
  _FixtureLoadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Fetches [url]. The browser reports a failed fetch as a foreign object, so
/// this wraps failures other than Dart [Error]s in a [_FixtureLoadException].
Future<String> _fetchText(String url) async {
  try {
    final response = await _jsFetch(url.toJS).toDart;

    return (await response.text().toDart).toDart;
  } on Object catch (error) {
    if (error is Error) rethrow;
    throw _FixtureLoadException('$error');
  }
}

/// The result of one fixture.
enum _FixtureStatus { pass, warn, fail, xfail, xpass, skip }

typedef _FixtureResult = ({_FixtureStatus status, String detail});

_FixtureResult _pass(String detail) =>
    (status: _FixtureStatus.pass, detail: detail);

_FixtureResult _warn(String detail) =>
    (status: _FixtureStatus.warn, detail: detail);

_FixtureResult _fail(String detail) =>
    (status: _FixtureStatus.fail, detail: detail);

/// The value at [key] in [json] as a [T], or null when the key is missing or
/// null. Any other type throws a [FormatException].
T? _optional<T>(Map<String, Object?> json, String key) => switch (json[key]) {
  null => null,
  final T value => value,
  _ => throw FormatException('Fixture field "$key" is not a $T'),
};

/// One fixture from a tier file.
final class _Fixture {
  _Fixture({
    required this.id,
    required this.name,
    required this.code,
    required this.nativeOnly,
    required this.expectError,
    required this.xfail,
    required this.scriptName,
    required this.expected,
    required this.expectedContains,
    required this.expectedSorted,
    required this.hasExternalFunctions,
    required this.resumeValues,
    required this.resumeErrors,
    required this.asyncResumeMap,
    required this.asyncErrorMap,
  });

  factory _Fixture.fromJson(Object? raw) {
    if (raw
        case final Map<String, Object?> json &&
            {
              'id': final int id,
              'name': final String name,
              'code': final String code,
            }) {
      return _Fixture(
        id: id,
        name: name,
        code: code,
        nativeOnly: _optional<bool>(json, 'nativeOnly') ?? false,
        expectError: _optional<bool>(json, 'expectError') ?? false,
        xfail: _optional<String>(json, 'xfail'),
        scriptName: _optional<String>(json, 'scriptName') ?? 'main.py',
        expected: json['expected'],
        expectedContains: _optional<String>(json, 'expectedContains'),
        expectedSorted: _optional<bool>(json, 'expectedSorted') ?? false,
        hasExternalFunctions: json['externalFunctions'] != null,
        resumeValues: _optional<List<Object?>>(json, 'resumeValues'),
        resumeErrors: _optional<List<Object?>>(json, 'resumeErrors')
            ?.map(
              (message) => switch (message) {
                final String text => text,
                _ => throw const FormatException(
                  'Fixture field "resumeErrors" holds a non-string',
                ),
              },
            )
            .toList(),
        asyncResumeMap: _optional<Map<String, Object?>>(
          json,
          'asyncResumeMap',
        ),
        asyncErrorMap: _optional<Map<String, Object?>>(json, 'asyncErrorMap'),
      );
    }
    throw FormatException('Malformed fixture: $raw');
  }

  final int id;
  final String name;
  final String code;
  final bool nativeOnly;
  final bool expectError;
  final String? xfail;
  final String scriptName;
  final Object? expected;
  final String? expectedContains;
  final bool expectedSorted;
  final bool hasExternalFunctions;
  final List<Object?>? resumeValues;
  final List<String>? resumeErrors;
  final Map<String, Object?>? asyncResumeMap;
  final Map<String, Object?>? asyncErrorMap;
}

List<_Fixture> _parseFixtures(String json) => switch (jsonDecode(json)) {
  final List<Object?> items => [
    for (final item in items) _Fixture.fromJson(item),
  ],
  _ => throw const FormatException('Expected a fixture list'),
};

/// Numbers match when their absolute difference is below 0.001. Lists compare
/// element by element and every other value by its Dart string form.
bool _valuesMatch(Object? actual, Object? expected) =>
    switch ((actual, expected)) {
      (null, null) => true,
      (final List<Object?> a, final List<Object?> b) =>
        a.length == b.length &&
            Iterable<int>.generate(a.length).every(
              (i) => _valuesMatch(a[i], b[i]),
            ),
      (final num a, final num b) => (b - a).abs() < 0.001,
      _ => '$actual' == '$expected',
    };

/// Emits a machine-readable result line to the browser console for the
/// headless ladder gate (tool/test_python_ladder.sh). `tier` is the fixture
/// FILE name (e.g. `tier_07_advanced.json`) so the key matches
/// known_failures.txt (`tier_file:test_name`). `ok` is false only for hard
/// failures. A warn, xfail, xpass or skip counts as passing for the gate.
void _emitLadderResult(
  String tierFile,
  String name,
  _FixtureStatus status,
) {
  final tier = tierFile.split('/').last;
  final payload = jsonEncode({
    'tier': tier,
    'name': name,
    'ok': status != _FixtureStatus.fail,
  });
  // print() is the headless gate's transport (dart2js -> console.log).
  // ignore: avoid_print
  print('LADDER_RESULT:$payload');
}

Future<void> main() async {
  var started = false;
  try {
    await withDemoPool((pool) async {
      started = true;
      _reportInit(true.toJS, 'Worker initialized'.toJS);
      await _runLadder(_LadderRunner(pool));
    });
  } on Exception catch (e) {
    if (started) rethrow;
    _reportInit(false.toJS, 'Failed to start the Monty worker: $e'.toJS);
    montyDemoFailed('ladder_showcase', 'Monty.start failed: $e');
  }
}

Future<void> _runLadder(_LadderRunner runner) async {
  var totalPassed = 0;
  var totalWarned = 0;
  var totalFailed = 0;
  var totalTests = 0;
  var totalSkipped = 0;
  var totalXfailed = 0;
  var totalXpassed = 0;

  for (final (:file, :label) in _tiers) {
    final tier = _tierNumber(file);
    _reportTierHeader(label.toJS);

    final List<_Fixture> fixtures;
    try {
      fixtures = _parseFixtures(await _fetchText(file));
    } on FormatException catch (e) {
      totalFailed++;
      _reportTierLoadError(tier, file, e);
      continue;
    } on _FixtureLoadException catch (e) {
      totalFailed++;
      _reportTierLoadError(tier, file, e);
      continue;
    }

    for (final fixture in fixtures) {
      totalTests++;
      final unsupported = _unsupportedPattern.hasMatch(fixture.code);

      if (fixture.nativeOnly || unsupported) {
        totalSkipped++;
        // `totalPassed` counts pass, skip, xfail and xpass. The headless gate
        // also accepts warnings, which are counted separately.
        totalPassed++;
        _reportResult(
          tier.toJS,
          fixture.id.toJS,
          fixture.name.toJS,
          fixture.code.toJS,
          _FixtureStatus.skip.name.toJS,
          (fixture.nativeOnly
                  ? 'Skipped (native only)'
                  : 'Skipped (unsupported Python form: del/globals)')
              .toJS,
        );
        _emitLadderResult(file, fixture.name, _FixtureStatus.skip);
        continue;
      }

      final (:status, :detail) = await runner.runFixture(fixture);

      switch (status) {
        case _FixtureStatus.skip:
          totalSkipped++;
          totalPassed++;
        case _FixtureStatus.pass:
          totalPassed++;
        case _FixtureStatus.warn:
          totalWarned++;
        case _FixtureStatus.fail:
          totalFailed++;
        case _FixtureStatus.xfail:
          totalXfailed++;
          totalPassed++;
        case _FixtureStatus.xpass:
          totalXpassed++;
          totalPassed++;
      }
      _reportResult(
        tier.toJS,
        fixture.id.toJS,
        fixture.name.toJS,
        fixture.code.toJS,
        status.name.toJS,
        detail.toJS,
      );
      _emitLadderResult(file, fixture.name, status);
    }
  }

  _reportDone(
    totalPassed.toJS,
    totalWarned.toJS,
    totalFailed.toJS,
    totalTests.toJS,
    totalSkipped.toJS,
    totalXfailed.toJS,
    totalXpassed.toJS,
  );

  // Completion marker for the headless gate. It lets the gate tell a finished
  // run from a Chrome crash/timeout that emitted only partial results.
  // ignore: avoid_print
  print('LADDER_DONE:${jsonEncode({'total': totalTests})}');
  // Raised after the tier loop finishes, including skips and reported
  // failures. Readiness does not mean every fixture passed.
  montyDemoReady('ladder_showcase');
}

void _reportTierLoadError(int tier, String file, Exception error) {
  _reportResult(
    tier.toJS,
    0.toJS,
    'Tier load error'.toJS,
    ''.toJS,
    _FixtureStatus.fail.name.toJS,
    'Failed to load $file: $error'.toJS,
  );
  _emitLadderResult(file, 'Tier load error', _FixtureStatus.fail);
}

/// Runs each executed fixture on the shared pool, on a fresh session.
final class _LadderRunner {
  _LadderRunner(this._pool);

  final Monty _pool;

  Future<_FixtureResult> runFixture(_Fixture fixture) async {
    final result = await _execute(fixture);
    if (fixture.xfail case final reason?) {
      return switch (result.status) {
        _FixtureStatus.fail || _FixtureStatus.warn => (
          status: _FixtureStatus.xfail,
          detail: 'xfail: $reason',
        ),
        _FixtureStatus.pass ||
        _FixtureStatus.xfail ||
        _FixtureStatus.xpass ||
        _FixtureStatus.skip => (
          status: _FixtureStatus.xpass,
          detail: 'xpass: expected failure did not occur',
        ),
      };
    }

    return result;
  }

  Future<_FixtureResult> _execute(_Fixture fixture) async {
    try {
      if (fixture.asyncResumeMap != null || fixture.asyncErrorMap != null) {
        return await _runAsync(fixture);
      }
      // `externalFunctions` only selects iterative execution. Its names are not
      // registered, so fixture code relies on Monty suspending direct calls to
      // undefined names, and the fixture's answers are supplied in call order.
      // See "Host calls without registration" in
      // packages/dart_monty/docs/api/suspend-and-resume.md.
      if (fixture.hasExternalFunctions) return await _runIterative(fixture);
      if (fixture.expectError) return await _runExpectError(fixture);

      return await _runSimple(fixture);
    } on Exception catch (e) {
      // Any other caught exception fails the fixture. The expected-error paths
      // accept a MontyError from the whole session operation, cleanup included.
      return _fail('Exception: $e');
    }
  }

  /// Runs [body] on a fresh session, named by the fixture's `scriptName`.
  Future<T> _onSession<T>(
    _Fixture fixture,
    Future<T> Function(MontySession session) body,
  ) => _pool.withSession(body, scriptName: fixture.scriptName);

  /// The status of a fixture that failed with [error].
  _FixtureResult _onError(MontyError error, _Fixture fixture) {
    if (fixture.expectError) {
      return _pass('Error (expected): ${formatDemoError(error)}');
    }

    return _fail('Python error: ${formatDemoError(error)}');
  }

  Future<_FixtureResult> _runSimple(_Fixture fixture) async {
    try {
      final value = await _onSession(fixture, (s) => s.feedRun(fixture.code));

      return _compareResult(_shape(value), fixture);
    } on MontyError catch (e) {
      return _fail('Python error: ${formatDemoError(e)}');
    }
  }

  Future<_FixtureResult> _runExpectError(_Fixture fixture) async {
    try {
      final value = await _onSession(fixture, (s) => s.feedRun(fixture.code));

      return (
        status: _FixtureStatus.warn,
        detail: 'Expected error but got value: ${_shape(value)}',
      );
    } on MontyError catch (e) {
      return _pass('Error (expected): ${formatDemoError(e)}');
    }
  }

  Future<_FixtureResult> _runIterative(_Fixture fixture) async {
    final resumeValues = fixture.resumeValues;
    final resumeErrors = fixture.resumeErrors;
    final answers = <ExternalResult>[
      if (resumeErrors != null)
        for (final message in resumeErrors)
          ExternalException(PythonException.runtimeError, message)
      else if (resumeValues != null)
        for (final value in resumeValues)
          ExternalReturnValue(MontyValue.fromDart(value)),
    ];

    try {
      return await _onSession(fixture, (session) async {
        var snapshot = await session.feedStart(fixture.code);
        for (final answer in answers) {
          if (snapshot is! FunctionSnapshot) {
            return _fail('Expected pending state');
          }
          snapshot = await snapshot.resume(answer);
        }
        if (snapshot is! MontyComplete) {
          return _fail('Still suspended after every answer: $snapshot');
        }

        if (fixture.expectError) {
          return _warn(
            'Expected error but got value: ${_shape(snapshot.output)}',
          );
        }

        return _compareResult(_shape(snapshot.output), fixture);
      });
    } on MontyError catch (e) {
      return _onError(e, fixture);
    }
  }

  Future<_FixtureResult> _runAsync(_Fixture fixture) async {
    final asyncResumeMap = fixture.asyncResumeMap ?? const {};
    final asyncErrorMap = fixture.asyncErrorMap ?? const {};

    try {
      return await _onSession(fixture, (session) async {
        // `ExternalFuture` defers a call's result.
        // `FutureSnapshot.pendingCallIds` lists the calls awaiting settlement,
        // and the ids need not arrive in
        // call order. Fixture maps key by zero-based call index, so this map
        // maps each actual call id to its zero-based call index. The adapter
        // requires non-null answers: a missing entry and an explicit null both
        // mean no answer, and a wait with no answers fails the fixture. See
        // packages/dart_monty/docs/api/suspend-and-resume.md and
        // packages/dart_monty/docs/concepts/async-host-calls.md.
        final indexByCallId = <int, int>{};
        ExternalSettledResult? answerFor(int callId) {
          final index = indexByCallId[callId];
          if (index == null) return null;
          if (asyncResumeMap['$index'] case final value?) {
            return ExternalReturnValue(MontyValue.fromDart(value));
          }
          if (asyncErrorMap['$index'] case final message?) {
            return ExternalException(PythonException.runtimeError, '$message');
          }

          return null;
        }

        var snapshot = await session.feedStart(fixture.code);
        while (snapshot is! MontyComplete) {
          switch (snapshot) {
            case final FunctionSnapshot call:
              indexByCallId[call.callId] = indexByCallId.length;
              snapshot = await call.resume(const ExternalFuture());
            case final FutureSnapshot wait:
              final results = <int, ExternalSettledResult>{
                for (final id in wait.pendingCallIds) id: ?answerFor(id),
              };
              if (results.isEmpty) {
                return _fail(
                  'No answer for pending calls ${wait.pendingCallIds}',
                );
              }
              snapshot = await wait.resume(results);
            case NameLookupSnapshot() || MontyComplete():
              return _fail('Unexpected suspension: $snapshot');
          }
        }

        if (fixture.expectError) {
          return _warn(
            'Expected error but got value: ${_shape(snapshot.output)}',
          );
        }

        return _compareResult(_shape(snapshot.output), fixture);
      });
    } on MontyError catch (e) {
      return _onError(e, fixture);
    }
  }

  /// [value] in the fixtures' JSON shape: tuples and sets tagged with
  /// `__type`, containers converted element by element.
  Object? _shape(MontyValue value) => switch (value) {
    MontyList(:final items) => [for (final item in items) _shape(item)],
    MontyTuple(:final items) => {
      '__type': 'tuple',
      'value': [for (final item in items) _shape(item)],
    },
    MontySet(:final items) || MontyFrozenSet(:final items) => {
      '__type': 'set',
      'value': [for (final item in items) _shape(item)],
    },
    MontyDict(:final pairs) => {
      for (final (key, item) in pairs) '${key.dartValue}': _shape(item),
    },
    ClassInstance() ||
    ClassType() ||
    ExternalModule() ||
    MontyBigInt() ||
    MontyBool() ||
    MontyBytes() ||
    MontyClassProxy() ||
    MontyClassTypeProxy() ||
    MontyComplex() ||
    MontyDate() ||
    MontyDateTime() ||
    MontyDecimal() ||
    MontyEllipsis() ||
    MontyExceptionValue() ||
    MontyFileHandle() ||
    MontyFloat() ||
    ExternalFunction() ||
    MontyInt() ||
    MontyNamedTuple() ||
    MontyNone() ||
    MontyNotImplemented() ||
    MontyPath() ||
    MontyStdTypeProxy() ||
    MontyString() ||
    MontyTime() ||
    MontyTimeDelta() ||
    MontyTimeZone() => value.dartValue,
  };

  /// Compares [actual] with the fixture's expectation as pass or warn.
  _FixtureResult _compareResult(Object? actual, _Fixture fixture) {
    final expected = fixture.expected;
    final expectedContains = fixture.expectedContains;

    if (expectedContains != null) {
      final str = '$actual';
      if (str.contains(expectedContains)) return _pass(str);

      return _warn(
        'Value: $str, expected to contain "$expectedContains"',
      );
    }

    // `expectedSorted` orders both lists by their string forms.
    if (fixture.expectedSorted &&
        actual is List<Object?> &&
        expected is List<Object?>) {
      final sortedActual = List<Object?>.of(actual)..sort(_compareObjects);
      final sortedExpected = List<Object?>.of(expected)..sort(_compareObjects);
      if (_valuesMatch(sortedActual, sortedExpected)) return _pass('$actual');

      return _warn(
        'Value: $actual, expected (sorted): $expected',
      );
    }

    if (_valuesMatch(actual, expected)) return _pass('$actual');

    return _warn(
      'Value: $actual, expected: $expected',
    );
  }
}

int _compareObjects(Object? a, Object? b) => '$a'.compareTo('$b');
