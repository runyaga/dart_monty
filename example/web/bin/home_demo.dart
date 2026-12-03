/// Showcase Hub demo: live hero snippet + 10-session checkout and snapshot
/// benchmark.
///
/// Browser caller and default Python: `web/index.html`. Build with
/// `bash example/web/run.sh` from the package root. Both actions return a JSON
/// string through a Promise, so the caller uses `JSON.parse(await ...)`.
library;

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

/// Runs the hero snippet on a fresh session. `feedRun` returns the value of the
/// last expression as a `MontyValue`, or `MontyNone()` when the code ends in a
/// statement. A dict arrives as `MontyDict`, an int as `MontyInt`. The session
/// closes when the callback returns.
Future<Map<String, Object?>> _runHero(Monty pool, String code) =>
    pool.withSession(
      (session) => runFeedWithPrints(session, code),
      // maxMemory is in bytes.
      limits: const ResourceLimits(
        maxFeedDuration: Duration(seconds: 5),
        maxMemory: 16 * 1024 * 1024,
      ),
    );

/// Runs ten fresh sessions one after another on the warmed pool. Each timing
/// covers checkout, execution and session cleanup, and the last iteration also
/// serializes a snapshot.
Future<Map<String, Object?>> _benchmarkSessions(Monty pool) async {
  const sessionCount = 10;
  final perSessionMs = <double>[];
  final totalWatch = Stopwatch()..start();
  var snapshotBytes = 0;

  for (var i = 0; i < sessionCount; i++) {
    final watch = Stopwatch()..start();
    // No `limits` here: feed duration and memory are unlimited, unlike the
    // hero's 5 second and 16 MiB limits.
    final bytes = await pool.withSession((session) async {
      // An assignment is a statement, so this feed returns `MontyNone()`.
      await session.feedRun('total = sum(x * x for x in range(1, 200 + $i))');
      if (i == sessionCount - 1) {
        // Serializes the idle session state, including `total`. This is not a
        // suspended-call snapshot. `length` counts bytes.
        // See packages/dart_monty/docs/user/suspend-and-restore.md.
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

/// Starts the pool and warms one session, or reports the failure and returns
/// null. A pool that started but failed its warmup is closed.
Future<Monty?> _bootPool() async {
  Monty? pool;
  var booted = false;
  try {
    // Caps the pool at 2 browser workers. The caller owns the pool and keeps it
    // open for the page's later actions.
    pool = await startDemoPool(maxProcesses: 2);
    // Warm one session so boot proves WASM worker execution actually works.
    // The `MontyInt(2)` result is discarded.
    await pool.withSession((session) => session.feedRun('1 + 1'));
    booted = true;

    return pool;
  } on Exception catch (error) {
    montyDemoFailed('home_demo', 'Monty.start failed: $error');

    return null;
  } finally {
    if (!booted) await pool?.close();
  }
}

Future<void> main() async {
  final pool = await _bootPool();
  if (pool == null) return;

  exposeDemoApi('HomeDemo', {
    'run': asyncJsonAction1((code) => _runHero(pool, code)),
    'benchmark': asyncJsonAction(() => _benchmarkSessions(pool)),
  });
  montyDemoReady('home_demo');
}
