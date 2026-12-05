part of 'worker_pool.dart';

/// Reserves replacement slots and backs off after failed starts.
final class _WorkerPoolRefill {
  Timer? _retry;
  int _delayMs = 100;
  int _failureEpoch = 0;

  void stop() => _retry?.cancel();

  void replenish(WorkerPool pool) {
    if (pool._closed || _retry != null) return;
    final wanted = pool.options.minProcesses - pool._liveWorkers;
    if (wanted <= 0) return;
    pool._liveWorkers += wanted;
    workerDelta(wanted, 0);
    for (var i = 0; i < wanted; i++) {
      unawaited(_start(pool));
    }
  }

  Future<void> _start(WorkerPool pool) async {
    final MontyChannel channel;
    try {
      channel = await _PoolSpawn(pool, () => _failed(pool)).start();
    } on Object {
      TelemetryMetrics.terminated.attribute(1, 'reason', 'refill_failed');

      return;
    }
    final worker = _newWorker(pool, channel, startingRefill: true);
    if (pool._closed) {
      pool._takeBack(worker, _LeaseDisposal(), forceRetire: true);

      return;
    }
    pool._idleWorkers.add(worker);
    workerDelta(0, 1);
    final successEpoch = _failureEpoch;
    if (pool._waiters.isNotEmpty) pool._waiters.removeFirst().complete();
    await Future<void>.delayed(Duration.zero);
    if (worker.startingRefill) {
      worker.startingRefill = false;
      if (_failureEpoch == successEpoch) _delayMs = 100;
    }
  }

  void _failed(WorkerPool pool) {
    if (pool._closed) return;
    _failureEpoch++;
    final delay = _delayMs;
    _delayMs = (_delayMs * 2).clamp(100, 30000);
    _retry ??= Timer(Duration(milliseconds: delay), () {
      _retry = null;
      replenish(pool);
    });
  }
}

_Worker _newWorker(
  WorkerPool pool,
  MontyChannel channel, {
  bool startingRefill = false,
}) {
  final worker = _Worker(pool._nextId++, channel)
    ..startingRefill = startingRefill;
  if (channel is ChannelReleaseEvidence) {
    unawaited(_observeIdleDeath(pool, worker, channel));
  }

  return worker;
}

/// Removes an idle worker after its transport confirms release.
Future<void> _observeIdleDeath(
  WorkerPool pool,
  _Worker worker,
  ChannelReleaseEvidence channel,
) async {
  try {
    await channel.resourceRelease;
  } on Object {
    return;
  }
  if (!pool._idleWorkers.remove(worker)) return;
  workerDelta(0, -1);
  TelemetryMetrics.terminated.attribute(1, 'reason', 'died_idle');
  if (worker.startingRefill) {
    worker.startingRefill = false;
    // Divergence: an idle worker's death is observed when it happens, not at the next checkout, so an immediate death counts as a failed spawn and backs off refill (upstream crates/monty-pool/src/pool.rs:305 at 1.5.0)
    pool._refill._failed(pool);
  }
  pool._releaseSlot();
}
