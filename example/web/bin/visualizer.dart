/// Algorithm Visualizer: runs Python sorting algorithms step-by-step via
/// `yield_state(...)` host-call suspensions, including mid-sort `.monty`
/// snapshot download and resume.
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:math';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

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

const _sortLimits = ResourceLimits(maxSuspensions: 100000);

Map<String, Object?> _parseConfig(String json) =>
    jsonDecode(json) as Map<String, Object?>;

List<int> _generateArray(int size, {bool descending = false}) {
  if (descending) return List.generate(size, (i) => size - i);
  final rng = Random();

  return List.generate(size, (_) => rng.nextInt(100) + 1);
}

JSArray<JSNumber> _toJsArray(List<Object?> list) => [
  for (final item in list)
    if (item is num) item.toJS,
].toJS;

Future<MontySnapshot> _resumeAutoSnapshot(MontySnapshot snapshot) =>
    switch (snapshot) {
      final FunctionSnapshot call => call.resumeAuto(),
      final NameLookupSnapshot lookup => lookup.resumeAuto(),
      final FutureSnapshot wait => wait.resumeAuto(),
      MontyComplete() => throw StateError('unreachable'),
    };

({List<Object?> arr, int i, int j, String action})? _parseYieldArgs(
  List<MontyValue> args,
) {
  if (args case [
    final rawArr,
    final rawI,
    final rawJ,
    final rawAction,
    ...,
  ]) {
    final arr = rawArr.dartValue;
    final i = rawI.dartValue;
    final j = rawJ.dartValue;
    final action = rawAction.dartValue;
    if (arr is List<Object?> && i is int && j is int && action is String) {
      return (arr: arr, i: i, j: j, action: action);
    }
  }

  return null;
}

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
    if (snapshot is! FunctionSnapshot ||
        snapshot.functionName != 'yield_state') {
      snapshot = await _resumeAutoSnapshot(snapshot);
      continue;
    }
    final step = _parseYieldArgs(snapshot.args);
    if (step == null) return false;
    final jsArr = _toJsArray(step.arr);
    _onStep(jsArr, step.i.toJS, step.j.toJS, step.action.toJS, jsRunId);

    if (step.action == 'done') {
      _onDone(jsArr, jsRunId);

      return true;
    }
    if (_isSnapshotRequested(jsRunId).toDart) {
      final bytes = await snapshot.dump();
      _onSnapshot(base64Encode(bytes).toJS, bytes.length.toJS, jsRunId);

      return false;
    }
    if (await _delayThenStopped(jsRunId)) return false;
    snapshot = await snapshot.resume(const ExternalReturnValue(MontyNone()));
  }
  final value = snapshot.output.dartValue;
  _onDone(_toJsArray(value is List<Object?> ? value : const []), jsRunId);

  return true;
}

String _sortTitle(Map<String, Object?> config) {
  final resume = config['resumeBase64'] as String?;
  if (resume != null && resume.isNotEmpty) return 'Resumed .monty Sort';
  final algorithm = config['algorithm'] as String? ?? 'bubble';

  return _algorithmNames[algorithm] ?? algorithm;
}

Future<MontySnapshot> _startOrRestoreSort(
  MontySession session,
  Map<String, Object?> config,
) {
  final resumeBase64 = config['resumeBase64'] as String?;
  if (resumeBase64 != null && resumeBase64.isNotEmpty) {
    return session.loadSnapshot(base64Decode(resumeBase64));
  }
  final size = (config['size'] as num?)?.toInt() ?? 25;
  final template = config['code'] as String? ?? '';
  final arr = _generateArray(size, descending: config['descending'] == true);

  return session.feedStart(template.replaceAll('INPUT_ARRAY', arr.toString()));
}

Future<void> _runSort(Monty pool, Map<String, Object?> config) async {
  final size = (config['size'] as num?)?.toInt() ?? 25;
  final runId = (config['runId'] as num?)?.toInt() ?? 0;
  final jsRunId = runId.toJS;
  _onSortStarted(_sortTitle(config).toJS, size.toJS, jsRunId);

  try {
    await pool.withSession(limits: _sortLimits, (session) async {
      final initial = await _startOrRestoreSort(session, config);
      await _driveSortLoop(initial, runId);
    });
  } on MontyError catch (e) {
    _onError('${e.exception.excType}: ${e.exception.message}'.toJS, jsRunId);
  } on Object catch (e) {
    _onError('Exception: $e'.toJS, jsRunId);
  }
}

Future<void> main() async {
  final Monty pool;
  try {
    pool = await startDemoPool();
  } on Object catch (e) {
    _onError('Failed to start the Monty worker: $e'.toJS);
    montyDemoFailed('visualizer', 'Monty.start failed: $e');

    return;
  }

  _onReady();
  montyDemoReady('visualizer');

  while (true) {
    final configJson = (await _waitForStart().toDart).toDart;
    await _runSort(pool, _parseConfig(configJson));
  }
}
