// Minimal native desktop and server example using the default process backend.
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Docs: https://runyaga.github.io/dart_monty/getting-started/install.html#native-desktop-and-server
// Run from example/native: dart run bin/main.dart
// Output: 42
// ignore_for_file: avoid_print
import 'package:dart_monty/dart_monty.dart';

// withPool and withSession await their callbacks, then close the session and
// the pool.
Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    // A feed that ends in an assignment returns MontyNone(). Globals persist
    // in the session for later feeds.
    await session.feedRun('value = 40');
    // feedRun returns the value of the last expression as a MontyValue. Here
    // it is MontyInt(42), and dartValue gives the Dart int 42.
    final result = await session.feedRun('value + 2');
    print(result.dartValue);
  }),
);
