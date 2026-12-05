// Docs: https://runyaga.github.io/dart_monty/api/host-modules.html#import-a-module
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Values: https://runyaga.github.io/dart_monty/concepts/values.html
// Run from packages/dart_monty: dart run example/weather.dart
//
// Examples print their results.
// ignore_for_file: avoid_print

import 'package:dart_monty/dart_monty.dart';

/// Supplies weather through a local host module.
Future<void> main() =>
    // withPool and withSession await their callbacks and release their
    // resources.
    Monty.withPool(
      (pool) => pool.withSession(
        (session) async {
          // feedRun returns the value of the last expression as a MontyValue,
          // or MontyNone() when the code ends in a statement. Here the last
          // expression is temperature("London"), so the result is MontyInt(18)
          // and the pattern below extracts its Dart int.
          final result = await session.feedRun(
            '''
from weather import temperature
temperature("London")
''',
          );
          if (result case MontyInt(:final value)) {
            // Prints: Temperature: 18
            print('Temperature: $value');
          } else {
            throw StateError('expected MontyInt, got $result');
          }
        },
        // Python imports this host module. Calls dispatch to
        // weather.temperature through the session's module map.
        // args holds positional MontyValue arguments and kwargs holds named
        // arguments. Python str and int cross the boundary as MontyString and
        // MontyInt.
        externalModules: {
          'weather': .module(
            ExternalModule({
              'temperature': ExternalFunction('temperature', (args, kwargs) {
                if (args case [
                  MontyString(value: final city),
                ] when kwargs.isEmpty) {
                  return city == 'London'
                      ? const MontyInt(18)
                      : const MontyInt(20);
                }
                throw const ExternalException(
                  PythonException.typeError,
                  'temperature() expects one str argument',
                );
              }),
            }),
          ),
        },
      ),
    );
