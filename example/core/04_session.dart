// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 04: Driving a feed by hand: feedStart and snapshots
//
// feedRun answers host calls itself. feedStart instead returns at each
// suspension as a MontySnapshot for the caller to answer, and at the end as
// MontyComplete. Each host function call and each OS call is a
// FunctionSnapshot. `resume()` answers the pending call and runs to the next
// suspension or completion. MontyComplete.output holds the final expression's
// value. ExternalReturnValue supplies the pending Python call's return value.
// .dartValue unwraps strings and integers to Dart values and converts Python
// tuples and lists to Dart lists.
// range, FileNotFoundError and RuntimeError are Python builtins, and import os
// supplies the OS module.
//
// Covers: feedStart, MontyComplete, FunctionSnapshot (functionName, args,
//         kwargs, isOsFunction, position), resume with ExternalReturnValue
//         and ExternalException, resumeNotHandled, resumeAuto.
//
// Docs: https://runyaga.github.io/dart_monty/api/suspend-and-resume.html#drive-a-suspended-feed
// Run: dart run example/core/04_session.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      await _manualLoop(session);
      await _exceptions(session);
      await _osCalls(session);
      await _auto(session);
    }),
  );
}

// ── Manual loop ──────────────────────────────────────────────────────────────
Future<void> _manualLoop(MontySession session) async {
  print('\n── manual loop ──');

  // Under feedStart, direct calls to undefined global names suspend.
  // fetch and load need no registration. An undefined name read as a value
  // suspends as a NameLookupSnapshot, and resuming it without a value raises
  // NameError.
  var snapshot = await session.feedStart('''
a = fetch("alpha")
b = fetch("beta", scale=10)
a + b
''');
  final calls = <String>[];
  while (snapshot is! MontyComplete) {
    switch (snapshot) {
      case FunctionSnapshot(
        :final functionName,
        :final args,
        :final kwargs,
        :final position,
      ):
        final key = switch (args) {
          [MontyString(:final value)] => value,
          _ => throw StateError('expected one string argument, got $args'),
        };
        final factor = switch (kwargs['scale']) {
          MontyInt(:final value) => value,
          _ => 1,
        };
        final suffix = kwargs.isEmpty ? '' : ', $kwargs';
        // The call-site byte ranges print as 4-18 and 23-46 for this source.
        // Positions are zero-based UTF-8 byte offsets. The end is exclusive.
        calls.add(
          '$functionName($key$suffix) at bytes '
          '${position.start}-${position.end}',
        );
        final value = key.length * factor;
        snapshot = await snapshot.resume(ExternalReturnValue(MontyInt(value)));
      case NameLookupSnapshot() || FutureSnapshot():
        throw StateError('unexpected suspension: $snapshot');
      case MontyComplete():
        break;
    }
  }
  // fetch(alpha) at bytes 4-18
  // fetch(beta, {scale: MontyInt(10)}) at bytes 23-46
  calls.forEach(print);
  // Prints: result: MontyInt(45)
  print('result: ${snapshot.output}');
  if (snapshot.output != const MontyInt(5 + 40)) {
    throw StateError('unexpected result: manual loop');
  }
}

// ── Answering with an exception ──────────────────────────────────────────────
Future<void> _exceptions(MontySession session) async {
  print('\n── resume with ExternalException ──');

  final snapshot = await session.feedStart('''
try:
    load("config")
    out = "loaded"
except FileNotFoundError as e:
    out = f"fallback ({e})"
out
''');
  final call = switch (snapshot) {
    final FunctionSnapshot s => s,
    _ => throw StateError('expected a host call, got $snapshot'),
  };
  print('rejecting ${call.functionName}(${call.args.single.dartValue})');
  // Raise FileNotFoundError("no such config") at the suspended load call.
  // Python catches it and the final expression becomes the fallback string.
  final done = await call.resume(
    const ExternalException(
      PythonException.fileNotFoundError,
      'no such config',
    ),
  );
  final output = switch (done) {
    MontyComplete(:final output) => output,
    _ => throw StateError('expected completion, got $done'),
  };
  // Prints: result: MontyString(fallback (no such config))
  print('result: $output');
  if (output != const MontyString('fallback (no such config)')) {
    throw StateError('unexpected result: raise');
  }
}

// ── OS calls are snapshots too ───────────────────────────────────────────────
Future<void> _osCalls(MontySession session) async {
  print('\n── os calls ──');

  var snapshot = await session.feedStart('''
import os
try:
    shell = os.getenv("SHELL")
except RuntimeError as e:
    shell = f"declined: {e}"
(os.getenv("HOME"), shell)
''');
  while (snapshot is! MontyComplete) {
    switch (snapshot) {
      case FunctionSnapshot(:final args):
        // os.getenv passes [name, default], so an omitted default arrives as
        // MontyNone. Prints, in order:
        // os call: os.getenv[MontyString(SHELL), MontyNone()]
        // os call: os.getenv[MontyString(HOME), MontyNone()]
        print('os call: ${snapshot.functionName}$args');
        if (!snapshot.isOsFunction) {
          throw StateError('unexpected result: isOsFunction');
        }
        final name = switch (args) {
          [MontyString(:final value), ...] => value,
          _ => throw StateError('expected a string name, got $args'),
        };
        snapshot = name == 'HOME'
            ? await snapshot.resume(
                const ExternalReturnValue(MontyString('/sandbox')),
              )
            // Declining this os.getenv raises RuntimeError, caught in the
            // script: 'os.getenv' is not supported in this environment
            : await snapshot.resumeNotHandled();
      case NameLookupSnapshot() || FutureSnapshot():
        throw StateError('unexpected suspension: $snapshot');
      case MontyComplete():
        break;
    }
  }
  final output = snapshot.output;
  // Prints: result: [/sandbox, declined: 'os.getenv' is not supported in this
  // environment]
  print('result: ${output.dartValue}');
  final home = switch (output) {
    MontyTuple(items: [MontyString(:final value), _]) => value,
    _ => throw StateError(
      'expected a 2-tuple starting with a string, got $output',
    ),
  };
  if (home != '/sandbox') {
    throw StateError('unexpected result: HOME');
  }
}

// ── resumeAuto: let the session answer from externalLookup ───────────────────
Future<void> _auto(MontySession session) async {
  print('\n── resumeAuto ──');

  var snapshot = await session.feedStart(
    '[double(i) for i in range(3)]',
    externalLookup: {
      // args holds the wrapped positional arguments, and _ ignores the keyword
      // arguments.
      'double': ExternalFunction(
        'double',
        (args, _) => switch (args) {
          [MontyInt(:final value)] => MontyInt(value * 2),
          _ => throw const ExternalException(
            PythonException.typeError,
            'double takes one integer',
          ),
        },
      ),
    },
  );
  // Each resumeAuto answers the current suspension from this feed's
  // externalLookup, then runs to the next suspension or completion.
  var steps = 0;
  while (snapshot is! MontyComplete) {
    switch (snapshot) {
      case SuspendedSnapshot():
        steps++;
        snapshot = await snapshot.resumeAuto();
      case MontyComplete():
        break;
    }
  }
  final output = snapshot.output;
  // Prints: 3 suspensions, result: [0, 2, 4]
  print('$steps suspensions, result: ${output.dartValue}');
  if (steps != 3) {
    throw StateError('unexpected result: steps');
  }
  // fromDart converts this Dart list to MontyList. Equality compares values.
  if (output != MontyValue.fromDart([0, 2, 4])) {
    throw StateError('unexpected result: resumeAuto');
  }
}
