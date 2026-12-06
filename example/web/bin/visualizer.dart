/// Algorithm Visualizer: runs Python sorting algorithms step-by-step via
/// `yield_state(...)` host-call suspensions, including mid-sort
/// `call.dump()` and `session.loadSnapshot()` resume.
///
/// Run with `web/visualizer.html`, which supplies the JavaScript callbacks
/// below and starts each sort through `waitForStart`. The Python templates are
/// in `web/examples.json` with setup `visualizer`. The `algorithm` field
/// supplies the display title and `code` supplies the program that runs.
///
/// Suspended snapshot bytes need `loadSnapshot`. Idle `session.dump()` bytes,
/// as in the snapshots demo, need `loadSession`. The `.monty` files of the two
/// demos are not interchangeable. The wrong loader throws `MontyRuntimeError`.
/// See https://github.com/runyaga/dart_monty/blob/main/docs/concepts/snapshots.md.
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

// Unlike `SnapshotsDemo` and `VfsDemo`, this page supplies global callbacks
// and a `waitForStart` request loop instead of an object of async actions.
@JS('onVisualizerReady')
external void _onReady();

@JS('onVisualizerStep')
external void _onStep(
  JSArray<JSNumber> arr,
  JSNumber i,
  JSNumber j,
  JSString action,
  JSNumber runId,
);

@JS('onVisualizerDone')
external void _onDone(JSArray<JSNumber> arr, JSNumber runId);

@JS('onVisualizerError')
external void _onError(JSString message, [JSNumber? runId]);

@JS('onVisualizerSortStarted')
external void _onSortStarted(JSString name, JSNumber size, JSNumber runId);

@JS('waitForStart')
external JSPromise<JSString> _waitForStart();

@JS('waitForStepDelay')
external JSPromise<JSAny?> _waitForStepDelay();

@JS('isStopped')
external JSBoolean _isStopped(JSNumber runId);

@JS('isSnapshotRequested')
external JSBoolean _isSnapshotRequested(JSNumber runId);

@JS('onVisualizerSnapshot')
external void _onSnapshot(JSString base64, JSNumber bytes, JSNumber runId);

@JS('onVisualizerStopped')
external void _onStopped(JSNumber runId);

const _algorithmNames = {
  'bubble': 'Bubble Sort',
  'selection': 'Selection Sort',
  'insertion': 'Insertion Sort',
  'quick': 'Quick Sort',
  'tim': 'Timsort',
  'shell': 'Shell Sort',
  'cocktail': 'Cocktail Sort',
  'sleep': 'Sleep Sort',
};

// 100000 raises the default suspension limit of 1000 for sorting steps.
// Duration and memory are uncapped, so a loop without suspensions can occupy
// the worker indefinitely.
const _sortLimits = ResourceLimits(maxSuspensions: 100000);

typedef _SortConfig = ({
  String? resumeBase64,
  String algorithm,
  String code,
  int size,
  int runId,
  bool descending,
});

_SortConfig _parseConfig(String json) {
  final config = decodeJsonObject(json);

  return (
    resumeBase64: jsonOptionalString(config, 'resumeBase64'),
    algorithm: jsonStringField(config, 'algorithm', 'bubble'),
    code: jsonStringField(config, 'code'),
    size: jsonIntField(config, 'size', 25),
    runId: jsonIntField(config, 'runId', 0),
    descending: config['descending'] == true,
  );
}

List<int> _generateArray(int size, {bool descending = false}) {
  if (descending) return List.generate(size, (i) => size - i);
  final rng = Random();

  return List.generate(size, (_) => rng.nextInt(100) + 1);
}

JSArray<JSNumber> _toJsArray(List<Object?> list) => [
  for (final item in list)
    if (item is num) item.toJS,
].toJS;

/// Reads the positional arguments `(list, int, int, str)` of `yield_state`.
/// The templates use the actions `compare`, `swap` and `done`.
({List<Object?> arr, int i, int j, String action})? _parseYieldArgs(
  List<MontyValue> args,
) => switch (args) {
  [
    MontyValue(dartValue: final List<Object?> arr),
    MontyInt(value: final i),
    MontyInt(value: final j),
    MontyString(value: final action),
    ...,
  ] =>
    (arr: arr, i: i, j: j, action: action),
  _ => null,
};

bool _haltIfStopped(JSNumber jsRunId) {
  if (!_isStopped(jsRunId).toDart) return false;
  _onStopped(jsRunId);

  return true;
}

Future<bool> _delayThenStopped(JSNumber jsRunId) async {
  await _waitForStepDelay().toDart;

  return _haltIfStopped(jsRunId);
}

Future<bool> _driveSortLoop(MontySnapshot initial, int runId) async {
  final jsRunId = runId.toJS;
  var snapshot = initial;
  while (snapshot is! MontyComplete) {
    if (_haltIfStopped(jsRunId)) return false;
    switch (snapshot) {
      case final FunctionSnapshot call when call.functionName == 'yield_state':
        final step = _parseYieldArgs(call.args);
        if (step == null) {
          _onError('yield_state expects (list, int, int, str)'.toJS, jsRunId);

          return false;
        }
        final jsArr = _toJsArray(step.arr);
        _onStep(jsArr, step.i.toJS, step.j.toJS, step.action.toJS, jsRunId);

        if (step.action == 'done') {
          // `done` ends the visualizer without resuming this call, so Python
          // code after it never runs. `withSession` closes the suspended
          // session. Without a `done` step, `MontyComplete` supplies the list.
          _onDone(jsArr, jsRunId);

          return true;
        }
        if (_isSnapshotRequested(jsRunId).toDart) {
          final bytes = await call.dump();
          _onSnapshot(base64Encode(bytes).toJS, bytes.length.toJS, jsRunId);

          return false;
        }
        if (await _delayThenStopped(jsRunId)) return false;
        snapshot = await call.resume(const ExternalReturnValue(MontyNone()));
      case final FunctionSnapshot call:
        // Function, name-lookup and future suspensions of other names use the
        // package's automatic handlers.
        snapshot = await call.resumeAuto();
      case final NameLookupSnapshot lookup:
        snapshot = await lookup.resumeAuto();
      case final FutureSnapshot wait:
        snapshot = await wait.resumeAuto();
      case MontyComplete():
        break;
    }
  }
  // `output` is the value of the last Python expression as a `MontyValue`, or
  // `MontyNone()` when the code ends in a statement. A template that ends in
  // the sorted list yields a `MontyList`.
  final output = snapshot.output;
  if (output case MontyValue(dartValue: final List<Object?> items)) {
    _onDone(_toJsArray(items), jsRunId);

    return true;
  }
  _onError('Expected a sorting result list, got $output'.toJS, jsRunId);

  return false;
}

String _sortTitle(_SortConfig config) {
  final resume = config.resumeBase64;
  if (resume != null && resume.isNotEmpty) return 'Resumed .monty Sort';

  return _algorithmNames[config.algorithm] ?? config.algorithm;
}

Future<MontySnapshot> _startOrRestoreSort(
  MontySession session,
  _SortConfig config,
) {
  final resumeBase64 = config.resumeBase64;
  if (resumeBase64 != null && resumeBase64.isNotEmpty) {
    // Restoring re-announces the saved suspension, so `_driveSortLoop` draws
    // and counts that step again before it resumes.
    return session.loadSnapshot(base64Decode(resumeBase64));
  }
  final arr = _generateArray(config.size, descending: config.descending);

  // `INPUT_ARRAY` is replaced in the source text before execution. It is not
  // an `inputs:` binding. The feed installs no `printCallback`, so Python
  // printing goes to the platform default sink, the browser console on web.
  // `feedStart` exposes suspensions so Dart can draw each step. A direct call
  // to the undefined global `yield_state` suspends as a `FunctionSnapshot`
  // without registration. It resumes with `MontyNone`. Other suspensions use
  // `resumeAuto`, and an unresolved call such as `other_fn(1)` raises
  // `NameError`. See
  // https://runyaga.github.io/dart_monty/concepts/host-functions.html#undefined-names.
  return session.feedStart(
    config.code.replaceAll('INPUT_ARRAY', arr.toString()),
  );
}

Future<void> _runSort(Monty pool, String configJson) async {
  JSNumber? jsRunId;
  try {
    final config = _parseConfig(configJson);
    jsRunId = config.runId.toJS;
    _onSortStarted(_sortTitle(config).toJS, config.size.toJS, jsRunId);

    // The session lasts for one sort or pause. Leaving the callback closes it,
    // including any suspended computation.
    await pool.withSession(limits: _sortLimits, (session) async {
      final initial = await _startOrRestoreSort(session, config);
      await _driveSortLoop(initial, config.runId);
    });
  } on MontyError catch (e) {
    _onError(formatDemoError(e).toJS, jsRunId);
  } on FormatException catch (e) {
    _onError('Invalid snapshot or config: $e'.toJS, jsRunId);
  } on Exception catch (e) {
    _onError('Exception: $e'.toJS, jsRunId);
  }
}

Future<void> main() async {
  final Monty pool;
  try {
    // The loop awaits one sort at a time, so one session is in use at once.
    pool = await startDemoPool();
  } on Exception catch (e) {
    _onError('Failed to start the Monty worker: $e'.toJS);
    montyDemoFailed('visualizer', 'Monty.start failed: $e');

    return;
  }

  _onReady();
  montyDemoReady('visualizer');

  try {
    while (true) {
      final configJson = (await _waitForStart().toDart).toDart;
      await _runSort(pool, configJson);
    }
  } finally {
    await pool.close();
  }
}
