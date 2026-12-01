// Subject: browser pool isolation and PID reporting.
@TestOn('browser')
@Tags(['demo', 'browser'])
library;

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

void main() {
  test('browser worker reports isolation and executes Python', () async {
    final pool = await Monty.start(
      checkoutTimeout: const Duration(seconds: 5),
      maxProcesses: 1,
    );
    try {
      expect(pool.isolation, Isolation.webWorker);
      final session = await pool.checkout(
        limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)),
      );
      try {
        expect(session.workerPid, isNull);
        expect(await session.feedRun('6 * 7'), const MontyInt(42));
      } finally {
        await session.close();
      }
    } finally {
      await pool.close();
    }
  });
}
