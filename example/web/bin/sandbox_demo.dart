/// Break-the-Sandbox Resource Limits & 4-Worker Parallel Pool Fault Isolation.
///
/// Browser caller, attack snippets and slider payloads: `web/sandbox.html`.
/// Build with `bash example/web/run.sh` from the package root. Both actions
/// return a JSON string through a Promise, so the caller uses
/// `JSON.parse(await ...)`.
///
/// `feedRun` returns the value of the last expression as a `MontyValue`, or
/// `MontyNone()` when the code ends in a statement. `len(bomb)` arrives as
/// `MontyInt` and the pi script's dict as `MontyDict`.
library;

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

Future<Map<String, Object?>> _runBounded(Monty pool, String payloadJson) async {
  final cfg = decodeJsonObject(payloadJson);
  final code = jsonStringField(cfg, 'code');
  // `maxMemoryKb` is KiB and becomes bytes for `maxMemory`. See
  // packages/dart_monty/docs/concepts/resource-limits.md for the limits.
  final limits = ResourceLimits(
    maxMemory: jsonIntField(cfg, 'maxMemoryKb', 256) * 1024,
    maxRecursionDepth: jsonIntField(cfg, 'maxRecursionDepth', 40),
    maxFeedDuration: Duration(
      milliseconds: jsonIntField(cfg, 'maxFeedMs', 400),
    ),
    maxSuspensions: jsonIntField(cfg, 'maxSuspensions', 100),
  );

  // A new empty virtual filesystem rooted at `/`. It reads no host files, so
  // `../../etc/passwd` resolves to the virtual `/etc/passwd`, which is absent
  // and fails with `FileNotFoundError`. `subprocess` is unavailable and fails
  // at import. See packages/dart_monty/docs/api/filesystem-and-os.md.
  final vfs = OSAccess();
  final result = await pool.withSession(
    limits: limits,
    (session) => runFeedWithPrints(session, code, os: vfs.call),
  );

  // After a feed result or a captured feed error, check that the pool serves
  // another session that returns 42. This does not show which worker served it
  // and sets no latency threshold.
  final probeWatch = Stopwatch()..start();
  final probe = await pool.withSession(
    limits: const ResourceLimits(maxFeedDuration: Duration(seconds: 2)),
    (session) => session.feedRun('21 * 2'),
  );
  probeWatch.stop();

  return {
    ...result,
    'poolHealthy': probe == const MontyInt(42),
    'recoveryMs': probeWatch.elapsedMicroseconds / 1000.0,
  };
}

const _piShardScript = '''
state = seed
inside = 0
for _ in range(samples):
    state = (1103515245 * state + 12345) & 0x7fffffff
    x = state / 0x7fffffff
    state = (1103515245 * state + 12345) & 0x7fffffff
    y = state / 0x7fffffff
    if x * x + y * y <= 1.0:
        inside += 1
{"inside": inside, "samples": samples, "pi": round(4.0 * inside / samples, 4)}
''';

Future<Map<String, Object?>> _runPoolShard(
  Monty pool,
  int slot,
  int samples, {
  required bool poison,
}) async {
  final limits = poison
      ? const ResourceLimits(
          maxMemory: 128 * 1024,
          maxFeedDuration: Duration(milliseconds: 500),
        )
      : const ResourceLimits(
          maxMemory: 8 * 1024 * 1024,
          maxFeedDuration: Duration(seconds: 5),
        );
  final code = poison
      ? '''
bomb = [0] * 500000
len(bomb)
'''
      : _piShardScript;
  final Map<String, Object?> result;
  final stopwatch = Stopwatch()..start();
  try {
    result = await pool.withSession(
      limits: limits,
      (session) => runFeedWithPrints(
        session,
        code,
        inputs: {
          'seed': MontyInt((slot + 1) * 10007),
          'samples': MontyInt(samples),
        },
      ),
    );
  } on Exception catch (error) {
    stopwatch.stop();

    return {
      'slot': slot + 1,
      'poisoned': poison,
      ...demoFailure(
        error,
        error is MontyError
            ? error.exception.excType
            : error.runtimeType.toString(),
        const [],
        stopwatch,
      ),
    };
  }

  // `poisoned` is the requested workload. A slot is a submitted job, not a
  // persistent worker. `seed` and `samples` bind Python names for normal
  // shards, and the poisoned allocation script ignores them.
  return {'slot': slot + 1, 'poisoned': poison, ...result};
}

({int inside, int samples, int succeeded}) _summarizeWorkers(
  List<Map<String, Object?>> workers,
) {
  var inside = 0;
  var samples = 0;
  var succeeded = 0;
  for (final worker in workers) {
    if (worker case {'ok': true, 'value': final Map<String, Object?> value}) {
      inside += jsonIntField(value, 'inside', 0);
      samples += jsonIntField(value, 'samples', 0);
      succeeded++;
    }
  }

  return (inside: inside, samples: samples, succeeded: succeeded);
}

Future<Map<String, Object?>> _runPoolBatch(
  Monty pool,
  String payloadJson,
) async {
  final cfg = decodeJsonObject(payloadJson);
  final poisonWorker2 = cfg['poisonWorker2'] == true;
  // Callers pass a positive `samples`. The fallbacks match the page sliders.
  final samples = jsonIntField(cfg, 'samples', 12000);

  final batchWatch = Stopwatch()..start();
  final workers = await Future.wait([
    for (var slot = 0; slot < 4; slot++)
      _runPoolShard(pool, slot, samples, poison: poisonWorker2 && slot == 1),
  ]);
  batchWatch.stop();

  final totals = _summarizeWorkers(workers);
  final combinedPi = totals.samples > 0
      ? totals.inside * 4.0 / totals.samples
      : null;

  // `ok` means batch collection completed. Each worker's own `ok` and the
  // `succeeded` count show whether its workload succeeded, and `combinedPi`
  // uses successful shards only.
  return {
    'ok': true,
    'totalMs': batchWatch.elapsedMicroseconds / 1000.0,
    'succeeded': totals.succeeded,
    'combinedPi': combinedPi,
    'workers': workers,
  };
}

Future<void> main() async {
  final Monty pool;
  try {
    // Four workers for the four concurrent shards. The caller owns the pool and
    // keeps it open for the page's later actions.
    pool = await startDemoPool(maxProcesses: 4);
  } on Exception catch (error) {
    montyDemoFailed('sandbox_demo', 'Monty.start failed: $error');

    return;
  }

  exposeDemoApi('SandboxDemo', {
    'runBounded': asyncJsonAction1((payload) => _runBounded(pool, payload)),
    'runPoolBatch': asyncJsonAction1((payload) => _runPoolBatch(pool, payload)),
  });
  montyDemoReady('sandbox_demo');
}
