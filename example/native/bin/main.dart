// Examples print their results.
// ignore_for_file: avoid_print
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    await session.feedRun('value = 40');
    print((await session.feedRun('value + 2')).dartValue);
  }),
);
