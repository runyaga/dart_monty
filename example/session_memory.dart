import 'dart:developer' as developer;

import 'package:dart_monty/dart_monty.dart';

/// Stores caller-owned values across Python feeds.
Future<void> main() async {
  final memory = <String, MontyValue>{};
  final modules = <String, Object?>{
    'memory': ExternalModule({
      'get': MontyHostFunction(
        'get',
        (args, _) =>
            memory[(args.first as MontyString).value] ?? const MontyNone(),
      ),
      'put': MontyHostFunction('put', (args, _) {
        memory[(args.first as MontyString).value] = args[1];
        return const MontyNone();
      }),
    }),
  };
  await Monty.withPool(
    (pool) => pool.withSession((session) async {
      await session.feedRun('from memory import put, get\nput("key", 42)');
      final result = await session.feedRun('get("key")');
      if (result != const MontyInt(42) || memory['key'] != result) {
        throw StateError('Memory result differs from the stored value');
      }
      developer.log('Memory result: $result', name: 'session_memory');
    }, externalModules: modules),
  );
}
