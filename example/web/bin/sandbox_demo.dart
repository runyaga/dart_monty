/// Break-the-Sandbox Resource Limits & 4-Worker Parallel Pool Fault Isolation.
library;

import 'dart:convert';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

Monty? _pool;

int _intOption(Map<String, Object?> map, String key, int fallback) =>
    (map[key] as num?)?.toInt() ?? fallback;

Future<Map<String, Object?>> _runBounded(String payloadJson) async {
  final pool = _pool;
  if (pool == null) return {'ok': false, 'error': 'Pool is not started'};
  final cfg = jsonDecode(payloadJson) as Map<String, Object?>;
  final code = cfg['code'] as String? ?? '';
  final limits = ResourceLimits(
    maxMemory: _intOption(cfg, 'maxMemoryKb', 1024) * 1024,
    maxRecursionDepth: _intOption(cfg, 'maxRecursionDepth', 64),
    maxFeedDuration: Duration(milliseconds: _intOption(cfg, 'maxFeedMs', 500)),
    maxSuspensions: _intOption(cfg, 'maxSuspensions', 100),
  );

  final vfs = OSAccess();
  final result = await pool.withSession(
    limits: limits,
    (session) => runFeedWithPrints(session, code, os: vfs.call),
  );

  // Verify the pool serves the very next request immediately after any fault.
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
  final code = poison ? 'bomb = [0] * 500000\nlen(bomb)' : _piShardScript;
  final result = await pool.withSession(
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

  return {'slot': slot + 1, 'poisoned': poison, ...result};
}

({int inside, int samples, int succeeded}) _summarizeWorkers(
  List<Map<String, Object?>> workers,
) {
  var inside = 0;
  var samples = 0;
  var succeeded = 0;
  for (final worker in workers) {
    final val = worker['value'];
    if (worker['ok'] == true && val is Map<String, Object?>) {
      inside += (val['inside'] as num?)?.toInt() ?? 0;
      samples += (val['samples'] as num?)?.toInt() ?? 0;
      succeeded++;
    }
  }

  return (inside: inside, samples: samples, succeeded: succeeded);
}

Future<Map<String, Object?>> _runPoolBatch(String payloadJson) async {
  final pool = _pool;
  if (pool == null) return {'ok': false, 'error': 'Pool is not started'};
  final cfg = jsonDecode(payloadJson) as Map<String, Object?>;
  final poisonWorker2 = cfg['poisonWorker2'] == true;
  final samples = _intOption(cfg, 'samples', 15000);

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

  return {
    'ok': true,
    'totalMs': batchWatch.elapsedMicroseconds / 1000.0,
    'succeeded': totals.succeeded,
    'combinedPi': combinedPi,
    'workers': workers,
  };
}

Future<void> main() async {
  try {
    _pool = await startDemoPool(maxProcesses: 4);
  } on Object catch (error) {
    montyDemoFailed('sandbox_demo', 'Monty.start failed: $error');

    return;
  }

  exposeDemoApi('SandboxDemo', {
    'runBounded': asyncJsonAction1(_runBounded),
    'runPoolBatch': asyncJsonAction1(_runPoolBatch),
  });
  montyDemoReady('sandbox_demo');
}
