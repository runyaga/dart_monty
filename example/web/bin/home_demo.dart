/// Showcase Hub demo: live hero snippet + 10-session cold-start benchmark.
library;

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

Monty? _pool;

Future<Map<String, Object?>> _runHero(String code) async {
  final pool = _pool;
  if (pool == null) return {'ok': false, 'error': 'Pool is not started'};

  return pool.withSession(
    (session) => runFeedWithPrints(session, code),
    limits: const ResourceLimits(
      maxFeedDuration: Duration(seconds: 5),
      maxMemory: 16 * 1024 * 1024,
    ),
  );
}

Future<Map<String, Object?>> _benchmarkSessions() async {
  final pool = _pool;
  if (pool == null) return {'ok': false, 'error': 'Pool is not started'};
  const sessionCount = 10;
  final perSessionMs = <double>[];
  final totalWatch = Stopwatch()..start();
  var snapshotBytes = 0;

  for (var i = 0; i < sessionCount; i++) {
    final watch = Stopwatch()..start();
    final bytes = await pool.withSession((session) async {
      await session.feedRun('total = sum(x * x for x in range(1, 200 + $i))');
      if (i == sessionCount - 1) {
        final dump = await session.dump();

        return dump.length;
      }

      return 0;
    });
    watch.stop();
    perSessionMs.add(watch.elapsedMicroseconds / 1000.0);
    if (bytes > 0) snapshotBytes = bytes;
  }
  totalWatch.stop();

  final avgMs = perSessionMs.reduce((a, b) => a + b) / perSessionMs.length;

  return {
    'ok': true,
    'sessions': sessionCount,
    'totalMs': totalWatch.elapsedMicroseconds / 1000.0,
    'avgMs': avgMs,
    'perSessionMs': perSessionMs,
    'snapshotBytes': snapshotBytes,
  };
}

Future<void> main() async {
  try {
    final pool = await startDemoPool(maxProcesses: 2);
    _pool = pool;
    // Warm one session so boot proves WASM worker execution actually works.
    await pool.withSession((session) => session.feedRun('1 + 1'));
  } on Object catch (error) {
    montyDemoFailed('home_demo', 'Monty.start failed: $error');

    return;
  }

  exposeDemoApi('HomeDemo', {
    'run': asyncJsonAction1(_runHero),
    'benchmark': asyncJsonAction(_benchmarkSessions),
  });
  montyDemoReady('home_demo');
}
