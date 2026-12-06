// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 01: Running code
//
// Monty.withPool starts a pool of worker processes and closes it when the
// body ends. `withSession` checks a worker out for one session and gives it
// back. feedRun runs a snippet and returns the value of its last
// expression as a MontyValue, or MontyNone. Interpolation prints wrappers such
// as MontyInt(1024) and MontyNone(). toDart() exposes Dart data, and
// MontyValue equality compares the represented values. The literal loop below
// shows Python values mapped to MontyValue variants.
//
// A Python exception that escapes the snippet throws MontyRuntimeError in
// Dart. The session survives it.
//
// Covers: Monty.withPool, Monty.withSession, MontySession.feedRun, inputs,
//         MontyRuntimeError, pattern matching on MontyValue.
//
// Docs: https://runyaga.github.io/dart_monty/getting-started/dart.html#run-an-expression
// Run: dart run example/core/01_one_shot.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  await Monty.withPool(
    (monty) => monty.withSession((session) async {
      // Native targets default to process workers and the PID varies per run.
      // workerPid is non-null for process isolation and null otherwise.
      print('isolation: ${monty.isolation.name}, PID: ${session.workerPid}');
      if (!(monty.isolation == Isolation.process
          ? session.workerPid != null
          : session.workerPid == null)) {
        throw StateError('unexpected result: transport PID');
      }
      // ── Arithmetic ────────────────────────────────────────────────────────
      final power = await session.feedRun('2 ** 10');
      print('2**10 = $power');
      if (power != const MontyInt(1024)) {
        throw StateError('unexpected result: 2 ** 10');
      }

      // ── Statements return None ────────────────────────────────────────────
      final none = await session.feedRun('x = 1');
      print('assignment => $none');
      if (none is! MontyNone) {
        throw StateError('unexpected result: assignment');
      }

      // ── String result ─────────────────────────────────────────────────────
      final text = switch (await session.feedRun('"py" + "thon"')) {
        MontyString(:final value) => value,
        final other => throw StateError('unexpected: $other'),
      };
      print('string: $text');
      if (text != 'python') {
        throw StateError('unexpected result: concat');
      }

      // ── Inputs bind persistent Python globals: x = 7 replaces x = 1 ───────
      final squared = await session.feedRun(
        'x * x',
        inputs: const {'x': MontyInt(7)},
      );
      print('7*7 = $squared');
      if (squared != const MontyInt(49)) {
        throw StateError('unexpected result: x * x');
      }

      // fromDart converts this Dart map and nested list into a Python dict
      // and list.
      // sorted is a Python builtin and needs no host registration.
      final maxValue = await session.feedRun(
        'sorted(d["xs"])[-1]',
        inputs: {
          'd': MontyValue.fromDart({
            'xs': [3, 9, 4],
          }),
        },
      );
      print('max = ${maxValue.toDart()}');
      if (maxValue != const MontyInt(9)) {
        throw StateError('unexpected result: inputs from Dart');
      }

      // ── A Python error throws ─────────────────────────────────────────────
      try {
        await session.feedRun('1 / 0');
        throw StateError('1 / 0 did not raise');
      } on MontyRuntimeError catch (e) {
        // Prints: error: ZeroDivisionError: division by zero
        print('error: ${e.exception.excType}: ${e.exception.message}');
        if (e.exception.excType != 'ZeroDivisionError') {
          throw StateError('unexpected result: excType');
        }
      }
      // This failed feed leaves the input binding x = 7 available afterwards.
      if (await session.feedRun('x') != const MontyInt(7)) {
        throw StateError('unexpected result: session survives an error');
      }

      // ── Pattern matching on MontyValue ────────────────────────────────────
      for (final code in [
        'None',
        'True',
        '42',
        '3.14',
        '"hello"',
        'b"bytes"',
        '[1,2,3]',
        '(1,2)',
        '{1,2}',
        '{"a":1}',
      ]) {
        _printValue(code, await session.feedRun(code));
      }
    }),
  );
}

void _printValue(String code, MontyValue montyValue) {
  final label = switch (montyValue) {
    MontyNone() => 'None',
    MontyBool(:final value) => 'Bool($value)',
    MontyInt(:final value) => 'Int($value)',
    MontyFloat(:final value) => 'Float($value)',
    MontyString(:final value) => 'Str("$value")',
    MontyBytes(:final value) => 'Bytes(${value.length}b)',
    MontyList(:final items) => 'List[${items.length}]',
    MontyTuple(:final items) => 'Tuple(${items.length})',
    MontySet(:final items) => 'Set{${items.length}}',
    MontyFrozenSet(:final items) => 'FrozenSet{${items.length}}',
    MontyDict(:final pairs) => 'Dict{${pairs.length}}',
    ClassInstance() ||
    ClassType() ||
    ExternalModule() ||
    MontyBigInt() ||
    MontyClassProxy() ||
    MontyClassTypeProxy() ||
    MontyComplex() ||
    MontyDate() ||
    MontyDateTime() ||
    MontyDecimal() ||
    MontyEllipsis() ||
    MontyExceptionValue() ||
    MontyFileHandle() ||
    ExternalFunction() ||
    MontyNamedTuple() ||
    MontyNotImplemented() ||
    MontyPath() ||
    MontyStdTypeProxy() ||
    MontyTime() ||
    MontyTimeDelta() ||
    MontyTimeZone() => montyValue.toString(),
  };
  print('$code => $label');
}
