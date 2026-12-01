import 'package:dart_monty/dart_monty.dart';

typedef SourceMountCheckout = Future<MontySession> Function();

typedef SourceMountPool =
    Future<void> Function(
      Future<void> Function(SourceMountCheckout) body, {
      int maxProcesses,
      Duration? requestTimeout,
    });

Future<void> withBrowserSourceMountPool(
  Future<void> Function(SourceMountCheckout) body, {
  int maxProcesses = 1,
  Duration? requestTimeout,
}) => Monty.withPool(
  (pool) => body(pool.checkout),
  maxProcesses: maxProcesses,
  requestTimeout: requestTimeout,
);
