// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 02: Stateful sessions
//
// A MontySession keeps its interpreter between feeds: variables, functions,
// classes and imports persist. Sessions share nothing with each other, and
// dump() captures one as bytes that loadSession() restores into a fresh
// session, in the same pool or another.
//
// Covers: Monty.start, checkout, feedRun, inputs, dump, loadSession,
//         session isolation, close.
//
// Docs: https://runyaga.github.io/dart_monty/getting-started/dart.html#keep-state-across-feeds
// Run: dart run example/core/02_stateful.dart

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  // Two workers: the original session stays checked out while restored opens.
  final monty = await Monty.start(maxProcesses: 2);
  try {
    final session = await monty.checkout();
    try {
      // ── State persists across feeds ───────────────────────────────────────
      // feedRun returns the final expression as a MontyValue. Assignments and
      // function definitions return MontyNone(). Integers print as MontyInt(n).
      // MontyValue equality compares represented values.
      await session.feedRun('x = 10');
      await session.feedRun('y = 20');
      final sum = await session.feedRun('x + y');
      print('x + y = $sum');
      if (sum != const MontyInt(30)) {
        throw StateError('unexpected result: x + y');
      }

      await session.feedRun('def square(n): return n * n');
      final squared = await session.feedRun('square(7)');
      print('square(7) = $squared');
      if (squared != const MontyInt(49)) {
        throw StateError('unexpected result: square(7)');
      }

      // ── Inputs bind persistent Python globals, replacing existing names ───
      // sum is a Python builtin.
      // fromDart converts the Dart list to a Python list of integers, and
      // inputs binds it to numbers before the code runs.
      await session.feedRun(
        'total = sum(numbers)',
        inputs: {
          'numbers': MontyValue.fromDart([1, 2, 3, 4, 5]),
        },
      );
      final total = await session.feedRun('total');
      print('sum = $total');
      if (total != const MontyInt(15)) {
        throw StateError('unexpected result: total');
      }

      // ── dump / loadSession ────────────────────────────────────────────────
      await session.feedRun('counter = 2');
      // dump leaves this session usable and captures its state at this point.
      // Later mutations do not change saved: counter = 2 and square stay.
      final saved = await session.dump();
      // Prints: dump: <n> bytes (n varies with the library version)
      print('dump: ${saved.length} bytes');

      await session.feedRun('counter += 100'); // changes this session only
      final mutated = await session.feedRun('counter');
      print('mutated: $mutated');
      if (mutated != const MontyInt(102)) {
        throw StateError('unexpected result: mutated');
      }

      // Restore into a fresh session: it starts where the dump was taken.
      // This checkout needs the second worker because session is still open.
      await monty.withSession((restored) async {
        await restored.loadSession(saved);
        final counter = await restored.feedRun('counter');
        print('restored: $counter');
        if (counter != const MontyInt(2)) {
          throw StateError('unexpected result: restored counter');
        }
        if (await restored.feedRun('square(3)') != const MontyInt(9)) {
          throw StateError('unexpected result: restored function');
        }
      });
    } finally {
      await session.close();
    }

    // ── Sessions are isolated ───────────────────────────────────────────────
    // A new session does not inherit the previous session's globals.
    // withSession awaits its callback, returns the result, then closes.
    // An undefined name lookup raises Python's builtin NameError.
    final seesX = await monty.withSession(
      (session) => session.feedRun('''
try:
    x
    seen = True
except NameError:
    seen = False
seen
'''),
    );
    // Python False becomes MontyBool(false), so this prints
    // a new session sees x: MontyBool(false)
    print('a new session sees x: $seesX');
    if (seesX != const MontyBool(false)) {
      throw StateError('unexpected result: isolation');
    }
  } finally {
    await monty.close();
  }
}
