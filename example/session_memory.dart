// Docs: https://runyaga.github.io/dart_monty/reference/host-modules.html#import-a-module
// Setup: https://runyaga.github.io/dart_monty/user/getting-started.html
// Values: https://runyaga.github.io/dart_monty/user/values.html
// Run from packages/dart_monty: dart run example/session_memory.dart
//
// Examples print their results.
// ignore_for_file: avoid_print

import 'package:dart_monty/dart_monty.dart';

/// Stores caller-owned values across Python feeds.
Future<void> main() {
  final memory = <String, MontyValue>{};
  // externalModules makes these host modules importable in this session.
  // Importing memory binds its exports. Calls dispatch as memory.get and
  // memory.put.
  // args holds positional MontyValue arguments and kwargs holds named
  // arguments. Python str, int and None cross the boundary as MontyString,
  // MontyInt and MontyNone.
  final modules = {
    'memory': ExternalModule({
      'get': MontyHostFunction(
        'get',
        (args, kwargs) => switch (args) {
          [MontyString(value: final key)] when kwargs.isEmpty =>
            memory[key] ?? const MontyNone(),
          _ => throw const ExternalException(
            'TypeError',
            'get() expects one str argument',
          ),
        },
      ),
      'put': MontyHostFunction('put', (args, kwargs) {
        if (args case [
          MontyString(value: final key),
          final value,
        ] when kwargs.isEmpty) {
          memory[key] = value;
          return const MontyNone();
        }
        throw const ExternalException(
          'TypeError',
          'put() expects a str key and a value',
        );
      }),
    }),
  };
  // withPool and withSession await their callbacks and release their
  // resources.
  return Monty.withPool(
    (pool) => pool.withSession((session) async {
      // feedRun returns the value of the last expression as a MontyValue, or
      // MontyNone() when the code ends in a statement. This feed ends in the
      // put call, which returns MontyNone().
      await session.feedRun('from memory import put, get\nput("key", 42)');
      // The same session keeps the imported get binding from the first feed.
      // Its callback reads the caller-owned Dart memory map.
      // The last expression is get("key"), so the result is MontyInt(42).
      final result = await session.feedRun('get("key")');
      if (result != const MontyInt(42) || memory['key'] != result) {
        throw StateError('Memory result differs from the stored value');
      }
      // .dartValue exposes the Dart value for printing.
      // Prints: Memory result: 42
      print('Memory result: ${result.dartValue}');
    }, externalModules: modules),
  );
}
