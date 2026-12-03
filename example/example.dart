// Run from the package directory: dart run example/example.dart
// The example prints Python results and the handled error.
// example/core/ holds one numbered example per API area.
// ignore_for_file: avoid_print

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  // withPool starts workers and closes the pool after its callback.
  await Monty.withPool(
    (pool) async {
      // withSession checks out a worker and closes the session afterward.
      await pool.withSession((session) async {
        // feedRun returns the last Python expression as a MontyValue.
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

        // Inputs bind Dart data to Python names without source interpolation.
        final subtotal = await session.feedRun(
          'sum(prices)',
          inputs: {
            'prices': MontyValue.fromDart([12, 8, 5]),
          },
        );
        print('Subtotal: ${subtotal.dartValue}'); // 25

        // Python calls a Dart host function through externalLookup.
        final greeting = await session.feedRun(
          'greet(customer)',
          inputs: {'customer': const MontyString('Ada')},
          externalLookup: {
            'greet': MontyHostFunction('greet', (args, kwargs) {
              final name = (args.single as MontyString).value;
              return MontyString('Hello, $name!');
            }),
          },
        );
        print('Greeting: ${greeting.dartValue}'); // Hello, Ada!

        // An uncaught Python exception reaches Dart as MontyRuntimeError.
        try {
          await session.feedRun('1 / 0');
        } on MontyRuntimeError catch (error) {
          print('Python error: ${error.exception.excType}');
          print(error.exception.message);
        }

        // This Python error leaves the session and its state usable.
        final retained = await session.feedRun('total');
        print('Retained total: ${retained.dartValue}'); // 18
      });
    },
    maxProcesses: 1,
  );
  print('Session and pool closed.');
}
