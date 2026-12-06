// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 17: a restore cannot loosen limits
//
// A dump remembers the limits its session ran under, and a restore keeps
// the stricter of the two: the dump's own limit and the receiving
// checkout's. A destination with roomier limits cannot widen what the
// dump was made under. A destination with tighter ones wins outright.
// The limits that a dump does not carry keep the destination's.
//
// Every probe here restores a dump into a fresh checkout and runs one
// primary expression in it. After an expected runtime error, a separate
// `1 + 1` feed checks that the session is still usable. Each primary probe
// starts from an independently restored state, so the recursion depth, the
// suspension budget, the heap, the feed and turn clocks and the total sleep
// are the ones the dump and the destination agree on.
//
// Covers: loadSession, loadSnapshot, ResourceLimits on restore,
//         FunctionSnapshot.resume, MontyRuntimeError.
//
// Docs: https://runyaga.github.io/dart_monty/api/suspend-and-resume.html#restore-under-destination-limits
// Run: dart run example/core/17_restore_limits.dart

import 'dart:io';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';

// ── The Python the checks run ───────────────────────────────────────────────

// len, range and eval are Python builtins supplied by the interpreter.
// time is a standard-library module that the interpreter provides.
//
const _bootstrap = '''
def recurse(n):
    if n <= 0:
        return 0
    return 1 + recurse(n - 1)

def allocate(n):
    return len('x' * n)

def spin():
    while True:
        pass

def calls(n):
    for i in range(n):
        tick()
    return n

def nap(seconds):
    import time
    time.sleep(seconds)
    return 7

42
''';

const _checkpoint = '''
gate()
gate()
expression = gate()
eval(expression)
''';

// Placeholder return value for `gate()` and `tick()` probes.
const _probeAck = MontyInt(0);

// ── The limits ───────────────────────────────────────────────────────────────

const _mainSource = ResourceLimits(
  maxRecursionDepth: 32,
  maxSuspensions: 5,
  maxMemory: 2097152,
  maxFeedDuration: Duration(seconds: 1),
  gcInterval: 1000,
);

const _turnSource = ResourceLimits(
  maxRecursionDepth: 32,
  maxSuspensions: 5,
  maxMemory: 2097152,
  maxTurnDuration: Duration(seconds: 1),
  gcInterval: 1000,
);

const _sleepSource = ResourceLimits(
  maxRecursionDepth: 32,
  maxSuspensions: 5,
  maxMemory: 2097152,
  maxTotalSleep: Duration(milliseconds: 250),
  gcInterval: 1000,
);

const _optionalSource = ResourceLimits(
  maxRecursionDepth: 32,
  maxSuspensions: 5,
  gcInterval: 1000,
);

const _mainLooser = ResourceLimits(
  maxRecursionDepth: 128,
  maxSuspensions: 20,
  maxMemory: 8388608,
  maxFeedDuration: Duration(seconds: 4),
  gcInterval: 10000,
);

const _mainTighter = ResourceLimits(
  maxRecursionDepth: 8,
  maxSuspensions: 3,
  maxMemory: 524288,
  maxFeedDuration: Duration(milliseconds: 250),
  gcInterval: 100,
);

const _turnLooser = ResourceLimits(maxTurnDuration: Duration(seconds: 4));
const _turnTighter = ResourceLimits(
  maxTurnDuration: Duration(milliseconds: 250),
);
const _sleepLooser = ResourceLimits(maxTotalSleep: Duration(seconds: 1));
const _sleepTighter = ResourceLimits(
  maxTotalSleep: Duration(milliseconds: 125),
);
const _memoryOnly = ResourceLimits(maxMemory: 524288);
const _feedOnly = ResourceLimits(maxFeedDuration: Duration(milliseconds: 250));
const _turnOnly = ResourceLimits(maxTurnDuration: Duration(milliseconds: 250));
const _sleepOnly = ResourceLimits(maxTotalSleep: Duration(milliseconds: 125));

// ── The shapes of the checks ────────────────────────────────────────────────

/// The limits a source session runs under.
enum _Profile { main, turn, sleep, optional }

/// What a dump holds: an idle session, or one parked on a call.
enum _Mode { idle, snapshot }

/// A dump of one profile in one mode, and the suspensions its source saw.
typedef _Dump = ({Uint8List bytes, int sourceSeen});

/// A destination policy with its display label.
enum _DestinationKind {
  omitted('omitted'),
  looser('looser'),
  tighter('tighter'),
  memory('memory'),
  feed('feed'),
  turn('turn'),
  sleep('sleep');

  const _DestinationKind(this.label);

  final String label;
}

/// A receiving checkout with its policy and requested limits.
typedef _Destination = ({_DestinationKind kind, ResourceLimits? limits});

/// One expression to run in a restored session, and what it must do.
sealed class _Probe {
  const _Probe(this.expression);

  final String expression;
}

/// A probe that must return [value].
final class _OkProbe extends _Probe {
  const _OkProbe(super.expression, this.value);

  final int value;
}

/// A probe that must raise [errorType], optionally with a message and a
/// traceback.
final class _FailProbe extends _Probe {
  const _FailProbe(
    super.expression,
    this.errorType, {
    this.exact,
    this.prefix,
    this.suffix,
    this.traceback = false,
  });

  final String errorType;
  final String? exact;
  final String? prefix;
  final String? suffix;
  final bool traceback;
}

/// What one probe did: it returned a value or raised an error, after
/// [returned] suspensions.
sealed class _DriveOutcome {
  const _DriveOutcome(this.returned);

  final int returned;
}

final class _DriveValue extends _DriveOutcome {
  const _DriveValue(this.output, super.returned);

  final MontyValue output;
}

final class _DriveError extends _DriveOutcome {
  const _DriveError(this.error, super.returned);

  final MontyRuntimeError error;
}

/// One run of a group: its label, its destinations and their probes.
typedef _Run = ({
  String label,
  List<_Destination> destinations,
  List<_Probe> Function(_Destination destination) probes,
});

/// One profile in one mode, with the runs that print its PASS lines.
typedef _Group = ({_Profile profile, _Mode mode, List<_Run> runs});

Future<void> main() async {
  try {
    _printPolicies();
    await Monty.withPool(
      _run,
      maxProcesses: 1,
      requestTimeout: const Duration(seconds: 15),
      feedDurationLimitGrace: const Duration(seconds: 5),
      turnDurationLimitGrace: const Duration(seconds: 5),
    );
  } on _CheckFailure catch (failure) {
    stderr.writeln(failure);
    exitCode = 1;

    return;
  }
  print('DEMO OK restore_limits');
}

// ── The policies the checks measure ─────────────────────────────────────────

void _printPolicies() {
  print('POLICY recursion main=32 omitted=32 looser=32 tighter=8');
  print('POLICY suspensions main=5 omitted=5 looser=5 tighter=3');
  print(
    'POLICY memory main=2097152 omitted=2097152 looser=2097152 tighter=524288',
  );
  print('POLICY feed main=1s omitted=1s looser=1s tighter=250ms');
  print('POLICY turn isolated=1s omitted=1s looser=1s tighter=250ms');
  print('POLICY sleep isolated=250ms omitted=250ms looser=250ms tighter=125ms');
  print(
    'POLICY gcInterval main=1000 omitted=1000 looser=1000 tighter=100 '
    'documentation-only',
  );
}

// ── The runs ────────────────────────────────────────────────────────────────

Future<void> _run(Monty monty) async {
  final dumps = await _sourceDumps(monty);
  print('PASS source-dumps');
  for (final group in _groups()) {
    for (final run in group.runs) {
      for (final destination in run.destinations) {
        await _probes(
          monty,
          dumps,
          group,
          destination,
          run.probes(destination),
        );
      }
      print('PASS ${run.label}');
    }
  }
}

List<_Group> _groups() => [
  _mainGroup(_Mode.idle),
  _mainGroup(_Mode.snapshot),
  _turnGroup(_Mode.idle),
  _turnGroup(_Mode.snapshot),
  _sleepGroup(_Mode.idle),
  _sleepGroup(_Mode.snapshot),
  _optionalGroup(_Mode.idle),
  _optionalGroup(_Mode.snapshot),
];

// ── The dumps the probes restore ────────────────────────────────────────────

Future<Map<(_Profile, _Mode), _Dump>> _sourceDumps(Monty monty) async {
  final dumps = <(_Profile, _Mode), _Dump>{};
  for (final profile in _Profile.values) {
    for (final mode in _Mode.values) {
      final dump = await _sourceDump(monty, profile, mode);
      dumps[(profile, mode)] = dump;
      print(
        'OBS dump profile=${profile.name} mode=${mode.name} '
        'bytes=${dump.bytes.length}',
      );
    }
  }

  return dumps;
}

Future<_Dump> _sourceDump(Monty monty, _Profile profile, _Mode mode) =>
    monty.withSession((session) async {
      // feedRun returns the final expression, 42. The definitions stay in the
      // session and are carried into both kinds of dump.
      final value = await session.feedRun(_bootstrap);
      if (value is! MontyInt || value.value != 42) {
        throw _fail('the ${profile.name} bootstrap did not return 42');
      }
      if (mode == _Mode.idle) {
        final bytes = await session.dump();
        if (bytes.isEmpty) {
          throw _fail('the idle dump of ${profile.name} is empty');
        }

        return (bytes: bytes, sourceSeen: 0);
      }

      return _suspendedDump(session, profile);
    }, limits: _sourceLimits(profile));

ResourceLimits _sourceLimits(_Profile profile) => switch (profile) {
  _Profile.main => _mainSource,
  _Profile.turn => _turnSource,
  _Profile.sleep => _sleepSource,
  _Profile.optional => _optionalSource,
};

Future<_Dump> _suspendedDump(MontySession session, _Profile profile) async {
  // gate and tick have no definition: calls suspend for the host to answer.
  var snapshot = await session.feedStart(_checkpoint);
  var seen = 0;
  while (seen < 2) {
    final gate = _gateOf(snapshot, profile);
    seen++;
    snapshot = await gate.resume(const ExternalReturnValue(_probeAck));
  }
  final third = _gateOf(snapshot, profile);
  seen++;
  final bytes = await third.dump();
  if (bytes.isEmpty) {
    throw _fail('the suspended dump of ${profile.name} is empty');
  }

  return (bytes: bytes, sourceSeen: seen);
}

FunctionSnapshot _gateOf(MontySnapshot snapshot, _Profile profile) {
  if (snapshot is! FunctionSnapshot) {
    throw _fail('the ${profile.name} checkpoint did not park on a call');
  }
  if (snapshot.functionName != 'gate' || snapshot.isOsFunction) {
    throw _fail('the ${profile.name} checkpoint did not park on gate');
  }

  return snapshot;
}

// ── One probe ───────────────────────────────────────────────────────────────

Future<void> _probes(
  Monty monty,
  Map<(_Profile, _Mode), _Dump> dumps,
  _Group group,
  _Destination destination,
  List<_Probe> probes,
) async {
  final dump = dumps[(group.profile, group.mode)];
  if (dump == null) {
    throw _fail('missing dump for ${group.profile.name}/${group.mode.name}');
  }
  for (final (index, probe) in probes.indexed) {
    await _probe(monty, dump, group, destination, index, probe);
  }
}

Future<void> _probe(
  Monty monty,
  _Dump dump,
  _Group group,
  _Destination destination,
  int index,
  _Probe probe,
) async {
  final id = _caseId(group, destination, index, probe.expression);
  // A session without limits defaults recursion and suspension ceilings to
  // 1000 each. Restoring a dump tightens them to the dump's 32 and 5.
  await monty.withSession((session) async {
    final stopwatch = Stopwatch()..start();
    final gate = await _restore(session, dump.bytes, group.mode);
    stopwatch.stop();
    print('OBS restore case=$id micros=${stopwatch.elapsedMicroseconds}');
    final outcome = await _drive(session, gate, probe);
    switch (outcome) {
      case _DriveValue(:final output):
        _expectValue(probe, output);
      case _DriveError(:final error):
        _expectFailure(probe, error);
        await _healthCheck(session);
    }
    // Loading restarts the suspension counter. The re-announced gate uses
    // one slot, then four ticks fit when the destination is omitted or
    // looser and two fit when it is tighter. returned_after_load therefore
    // prints 5, 5 and 3 while source_seen is 3.
    if (group.mode == _Mode.snapshot && probe.expression == 'calls(30)') {
      final seen = dump.sourceSeen;
      print(
        'OBS carry case=$id source_seen=$seen '
        'returned_after_load=${outcome.returned}',
      );
    }
  }, limits: destination.limits);
}

Future<FunctionSnapshot?> _restore(
  MontySession session,
  Uint8List bytes,
  _Mode mode,
) async {
  if (mode == _Mode.idle) {
    await session.loadSession(bytes);

    return null;
  }

  return switch (await session.loadSnapshot(bytes)) {
    final FunctionSnapshot snapshot
        when snapshot.functionName == 'gate' && !snapshot.isOsFunction =>
      snapshot,
    final other => throw _fail(
      'the restored checkpoint is not the gate: $other',
    ),
  };
}

/// Runs [probe] to completion. A [gate] resumes the restored checkpoint with
/// the probe, and no gate feeds the probe to the restored idle session.
Future<_DriveOutcome> _drive(
  MontySession session,
  FunctionSnapshot? gate,
  _Probe probe,
) async {
  final expression = probe.expression;
  var returned = 0;
  var sleeps = 0;
  try {
    final MontySnapshot first;
    if (gate == null) {
      first = await session.feedStart(expression);
    } else {
      returned = 1;
      // This string becomes the return value of the paused third gate().
      // The saved checkpoint then evaluates it.
      first = await gate.resume(ExternalReturnValue(MontyString(expression)));
    }
    var snapshot = first;
    while (snapshot is! MontyComplete) {
      returned++;
      if (returned > 30) {
        throw _fail('${probe.expression}: too many suspensions');
      }
      switch (snapshot) {
        case final FunctionSnapshot call:
          if (call.isOsFunction && call.functionName == 'system.sleep') {
            sleeps++;
          }
          _expectCall(call, probe);
          // Python time.sleep(seconds) arrives as an OS system.sleep call.
          // This driver answers at once instead of waiting, and the requested
          // duration still counts toward the sleep limit.
          snapshot = await call.resume(const ExternalReturnValue(_probeAck));
        case FutureSnapshot() || NameLookupSnapshot():
          throw _fail(
            '${probe.expression}: unexpected ${snapshot.runtimeType}',
          );
        case MontyComplete():
          break;
      }
    }
    if (probe.expression.startsWith('nap') && sleeps != 1) {
      throw _fail('${probe.expression}: expected one system.sleep call');
    }

    return _DriveValue(snapshot.output, returned);
  } on MontyRuntimeError catch (error) {
    return _DriveError(error, returned);
  }
}

void _expectCall(FunctionSnapshot snapshot, _Probe probe) {
  final expression = probe.expression;
  if (expression.startsWith('calls')) {
    if (snapshot.functionName != 'tick' || snapshot.isOsFunction) {
      throw _fail('$expression: expected a tick call');
    }

    return;
  }
  if (expression.startsWith('nap')) {
    if (!snapshot.isOsFunction || snapshot.functionName != 'system.sleep') {
      throw _fail('$expression: expected a system.sleep call');
    }

    return;
  }
  throw _fail('$expression: unexpected ${snapshot.functionName}');
}

// ── What a probe must show ──────────────────────────────────────────────────

void _expectValue(_Probe probe, MontyValue output) {
  switch (probe) {
    case _OkProbe(:final expression, :final value):
      if (output != MontyInt(value)) {
        throw _fail('$expression: expected $value, got $output');
      }
    case _FailProbe(:final expression, :final errorType):
      throw _fail('$expression: expected $errorType');
  }
}

void _expectFailure(_Probe probe, MontyRuntimeError error) {
  final actual = error.exception.excType;
  switch (probe) {
    case _OkProbe(:final expression):
      throw _fail('$expression: unexpected $actual');
    case _FailProbe(:final expression, :final errorType, :final traceback):
      if (actual != errorType) {
        throw _fail('$expression: expected $errorType, got $actual');
      }
      _expectMessage(probe, error.exception.message ?? '');
      if (traceback && error.traceback.isEmpty) {
        throw _fail('$expression: the error carries no traceback');
      }
  }
}

void _expectMessage(_FailProbe probe, String message) {
  final expression = probe.expression;
  final exact = probe.exact;
  if (exact != null && message != exact) {
    throw _fail('$expression: expected "$exact", got "$message"');
  }
  final prefix = probe.prefix;
  if (prefix != null && !message.startsWith(prefix)) {
    throw _fail('$expression: expected "$prefix...", got "$message"');
  }
  final suffix = probe.suffix;
  if (suffix != null && !message.endsWith(suffix)) {
    throw _fail('$expression: expected "...$suffix", got "$message"');
  }
}

Future<void> _healthCheck(MontySession session) async {
  final value = await session.feedRun('''
1 + 1
''');
  if (value != const MontyInt(2)) {
    throw _fail('the session is not healthy after the error');
  }
}

String _caseId(
  _Group group,
  _Destination destination,
  int index,
  String expression,
) {
  final slug = expression
      .replaceAll(_nonAlphanumeric, '-')
      .replaceAll(_trailingDash, '');

  return '${group.mode.name}-${group.profile.name}-'
      '${destination.kind.label}-$index-$slug';
}

final _nonAlphanumeric = RegExp('[^a-z0-9]+');
final _trailingDash = RegExp(r'-$');

_CheckFailure _fail(String message) => _CheckFailure(message);

/// A check failure reported by `main`.
final class _CheckFailure implements Exception {
  const _CheckFailure(this.message);

  final String message;

  @override
  String toString() => 'restore_limits: $message';
}

// ── The probes of every group ───────────────────────────────────────────────

_Group _mainGroup(_Mode mode) => (
  profile: _Profile.main,
  mode: mode,
  runs: [
    (
      label: '${mode.name}-omitted',
      destinations: const [(kind: _DestinationKind.omitted, limits: null)],
      probes: (_) => _mainProbes(tighter: false),
    ),
    (
      label: '${mode.name}-looser',
      destinations: const [
        (kind: _DestinationKind.looser, limits: _mainLooser),
      ],
      probes: (_) => _mainProbes(tighter: false),
    ),
    (
      label: '${mode.name}-tighter',
      destinations: const [
        (kind: _DestinationKind.tighter, limits: _mainTighter),
      ],
      probes: (_) => _mainProbes(tighter: true),
    ),
  ],
);

List<_Probe> _mainProbes({required bool tighter}) {
  if (tighter) {
    return [
      const _OkProbe('recurse(2)', 2),
      const _OkProbe('allocate(4096)', 4096),
      const _OkProbe('calls(1)', 1),
      const _OkProbe('7', 7),
      const _FailProbe('recurse(16)', 'RecursionError'),
      const _FailProbe('allocate(1048576)', 'MemoryError', traceback: true),
      const _FailProbe(
        'calls(30)',
        'RuntimeError',
        exact: 'suspension limit 3 exceeded',
      ),
      const _FailProbe(
        'spin()',
        'TimeoutError',
        prefix: 'feed time limit exceeded:',
        suffix: '> 250ms',
      ),
    ];
  }

  return [
    const _OkProbe('recurse(2)', 2),
    const _OkProbe('recurse(16)', 16),
    const _OkProbe('allocate(4096)', 4096),
    const _OkProbe('allocate(1048576)', 1048576),
    const _OkProbe('calls(1)', 1),
    const _OkProbe('7', 7),
    const _FailProbe('recurse(64)', 'RecursionError'),
    const _FailProbe('allocate(4194304)', 'MemoryError', traceback: true),
    const _FailProbe(
      'calls(30)',
      'RuntimeError',
      exact: 'suspension limit 5 exceeded',
    ),
    const _FailProbe(
      'spin()',
      'TimeoutError',
      prefix: 'feed time limit exceeded:',
      suffix: '> 1s',
    ),
  ];
}

_Group _turnGroup(_Mode mode) => (
  profile: _Profile.turn,
  mode: mode,
  runs: [
    (
      label: '${mode.name}-turn',
      destinations: const [
        (kind: _DestinationKind.omitted, limits: null),
        (kind: _DestinationKind.looser, limits: _turnLooser),
        (kind: _DestinationKind.tighter, limits: _turnTighter),
      ],
      probes: (destination) =>
          _turnProbes(tighter: destination.kind == _DestinationKind.tighter),
    ),
  ],
);

List<_Probe> _turnProbes({required bool tighter}) => [
  const _OkProbe('7', 7),
  _FailProbe(
    'spin()',
    'TimeoutError',
    prefix: 'turn time limit exceeded:',
    suffix: tighter ? '> 250ms' : '> 1s',
  ),
];

_Group _sleepGroup(_Mode mode) => (
  profile: _Profile.sleep,
  mode: mode,
  runs: [
    (
      label: '${mode.name}-sleep',
      destinations: const [
        (kind: _DestinationKind.omitted, limits: null),
        (kind: _DestinationKind.looser, limits: _sleepLooser),
        (kind: _DestinationKind.tighter, limits: _sleepTighter),
      ],
      probes: (destination) =>
          _sleepProbes(tighter: destination.kind == _DestinationKind.tighter),
    ),
  ],
);

List<_Probe> _sleepProbes({required bool tighter}) => [
  const _OkProbe('nap(0.0625)', 7),
  _FailProbe(
    tighter ? 'nap(0.25)' : 'nap(0.5)',
    'TimeoutError',
    exact: tighter
        ? 'sleep limit exceeded: 250ms > 125ms'
        : 'sleep limit exceeded: 500ms > 250ms',
  ),
];

_Group _optionalGroup(_Mode mode) => (
  profile: _Profile.optional,
  mode: mode,
  runs: [
    (
      label: '${mode.name}-optional',
      destinations: const [
        (kind: _DestinationKind.memory, limits: _memoryOnly),
        (kind: _DestinationKind.feed, limits: _feedOnly),
        (kind: _DestinationKind.turn, limits: _turnOnly),
        (kind: _DestinationKind.sleep, limits: _sleepOnly),
        (kind: _DestinationKind.omitted, limits: null),
      ],
      probes: (destination) => _optionalProbes(destination.kind),
    ),
  ],
);

List<_Probe> _optionalProbes(_DestinationKind destination) =>
    switch (destination) {
      _DestinationKind.memory => [
        const _OkProbe('allocate(4096)', 4096),
        const _FailProbe('allocate(1048576)', 'MemoryError', traceback: true),
      ],
      _DestinationKind.feed => [
        const _OkProbe('7', 7),
        const _FailProbe(
          'spin()',
          'TimeoutError',
          prefix: 'feed time limit exceeded:',
          suffix: '> 250ms',
        ),
      ],
      _DestinationKind.turn => [
        const _OkProbe('7', 7),
        const _FailProbe(
          'spin()',
          'TimeoutError',
          prefix: 'turn time limit exceeded:',
          suffix: '> 250ms',
        ),
      ],
      _DestinationKind.sleep => [
        const _OkProbe('nap(0.0625)', 7),
        const _FailProbe(
          'nap(0.25)',
          'TimeoutError',
          exact: 'sleep limit exceeded: 250ms > 125ms',
        ),
      ],
      _DestinationKind.omitted => [
        const _OkProbe('allocate(4194304)', 4194304),
        const _OkProbe('nap(0.5)', 7),
        const _OkProbe('7', 7),
      ],
      _DestinationKind.looser || _DestinationKind.tighter =>
        throw ArgumentError.value(destination, 'destination', 'not optional'),
    };
