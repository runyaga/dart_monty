// Docs: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Run from the package directory: dart run example/example.dart
// The example prints Python results and the handled error.
// example/core/ holds numbered examples by topic and the combined
// example/core/example.dart.
// ignore_for_file: avoid_print

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  // withPool starts workers, awaits its callback, then closes the pool.
  await Monty.withPool(
    // withSession checks out a worker, awaits its callback, then closes the
    // session.
    (pool) => pool.withSession((session) async {
      // feedRun returns the value of the last expression as a MontyValue, or
      // MontyNone() when the code ends in a statement. A Python int arrives as
      // MontyInt. value and dartValue both give the Dart int.
      // Other conversions: https://runyaga.github.io/dart_monty/concepts/values.html
      final answer = await session.feedRun('6 * 7');
      if (answer case MontyInt(:final value)) {
        print('Answer: $value'); // 42
      }

      // Variables and functions persist across feeds in this session.
      await session.feedRun('''
total = 10
def add_to_total(amount):
    global total
    total += amount
    return total
''');
      final first = await session.feedRun('add_to_total(5)');
      final second = await session.feedRun('add_to_total(3)');
      print(
        'Running total: ${first.dartValue}, ${second.dartValue}',
      ); // 15, 18

      // Inputs bind Dart data to Python globals before the code runs, without
      // source interpolation. The bindings stay available in later feeds.
      // fromDart converts the Dart list to a MontyList of MontyInt, which
      // Python sees as a list of ints. sum is a Python builtin.
      final subtotal = await session.feedRun(
        'sum(prices)',
        inputs: {
          'prices': MontyValue.fromDart(const [12, 8, 5]),
        },
      );
      print('Subtotal: ${subtotal.dartValue}'); // 25

      // greet is not defined in Python. Calling it suspends the feed, and
      // feedRun resolves the call through externalLookup with no separate
      // registration. The map key is the Python name. args and kwargs hold
      // MontyValues, and the callback returns a MontyValue to Python.
      // Details: https://runyaga.github.io/dart_monty/api/suspend-and-resume.html
      final greeting = await session.feedRun(
        'greet(customer)',
        inputs: {'customer': const MontyString('Ada')},
        externalLookup: {
          'greet': ExternalFunction('greet', (args, kwargs) {
            if (args case [
              MontyString(value: final name),
            ] when kwargs.isEmpty) {
              return MontyString('Hello, $name!');
            }
            throw const ExternalException(
              PythonException.typeError,
              'greet() expects one str argument',
            );
          }),
        },
      );
      print('Greeting: ${greeting.dartValue}'); // Hello, Ada!

      // An uncaught Python exception reaches Dart as MontyRuntimeError.
      try {
        await session.feedRun('1 / 0');
      } on MontyRuntimeError catch (error) {
        print('Python error: ${error.exception.excType}'); // ZeroDivisionError
        print(error.exception.message); // division by zero
      }

      // This Python error leaves the session and its state usable.
      final retained = await session.feedRun('total');
      print('Retained total: ${retained.dartValue}'); // 18
    }),
    maxProcesses: 1, // Bounds this sequential example to one worker.
  );
  print('Session and pool closed.');
}
