import 'dart:developer' as developer;

import 'package:dart_monty/dart_monty.dart';

/// Supplies weather through a local host module.
Future<void> main() => Monty.withPool(
  (pool) => pool.withSession(
    (session) async {
      final result = await session.feedRun(
        'from weather import temperature\ntemperature("London")',
      );
      developer.log('Temperature: $result', name: 'weather');
    },
    externalModules: {
      'weather': ExternalModule({
        'temperature': MontyHostFunction('temperature', (args, _) {
          final city = (args.first as MontyString).value;
          return MontyInt(city == 'London' ? 18 : 20);
        }),
      }),
    },
  ),
);
