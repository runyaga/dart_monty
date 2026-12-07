/// The worker pool: upstream `monty-pool`'s lifecycle in one pure-Dart
/// implementation over [MontyChannel].
///
/// The channel is the only backend-specific part, chosen by
/// `channel_factory.dart`'s conditional import.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:async';
import 'dart:collection';

import 'package:dart_monty/src/core/reentrant_pool_exhausted_error.dart';
import 'package:dart_monty/src/core/resource_limits.dart';
import 'package:dart_monty/src/protocol/interpreter_lifecycle_limits.dart';
import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/channel_factory.dart' as chf;
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_metrics.dart';
import 'package:meta/meta.dart';

part 'worker_pool_refill.dart';

/// Starts one worker.
typedef OpenChannel = SpawnHandle Function();

// Internal pool access supports transport and lifecycle tests.
// ignore: exports
/// Owns workers and dedicates one to each active checkout.
///
/// The pool reuses idle workers, removes workers that fail while idle, and
/// grows lazily to [PoolOptions.maxProcesses]. [close] refuses new work but
/// lets existing acquisitions and leases continue. A released worker serves
/// an existing waiter after close and is killed when no waiter remains.
final class WorkerPool {
  WorkerPool._(
    this.options,
    this._maxProcesses,
    this._startupTimeout,
    this.isolation,
    this._open,
  );

  /// How long a starting worker may take to become ready before it is
  /// cancelled and fails as [MontyCrashedError].
  ///
  /// Covers a Web Worker that loads but never greets.
  static const Duration defaultStartupTimeout = Duration(seconds: 30);

  /// The settings the pool was started with.
  final PoolOptions options;

  /// [PoolOptions.maxProcesses], or the platform's default.
  final int _maxProcesses;

  /// See [defaultStartupTimeout].
  final Duration _startupTimeout;

  /// The selected transport's isolation.
  final Isolation isolation;

  final OpenChannel _open;
  final List<_Worker> _idleWorkers = [];
  final Queue<Completer<void>> _waiters = Queue();
  int _liveWorkers = 0;
  int _nextId = 1;
  bool _closed = false;
  Future<void>? _closing;
  final _releaseBarrier = _ReleaseBarrier();
  final _refill = _WorkerPoolRefill();

  /// Idle workers now. Diagnostics and tests: stale once returned.
  int get idleWorkers => _idleWorkers.length;

  /// Slots taken now: idle, checked-out and starting workers.
  int get liveWorkers => _liveWorkers;

  /// Starts a worker pool from validated options.
  ///
  /// If one initial worker fails, this call cancels pending starts and closes
  /// workers already ready before rethrowing the first failure.
  static Future<WorkerPool> start([
    // Injectable startup settings support pool tests.
    // ignore: unnecessary-optional-parameters
    PoolOptions options = const PoolOptions(),
    // Injectable startup settings support pool tests.
    // ignore: unnecessary-optional-parameters
    OpenChannel? open,
    // Injectable startup settings support pool tests.
    // ignore: unnecessary-optional-parameters
    Duration startupTimeout = defaultStartupTimeout,
  ]) async {
    options._validate();
    final min = options.minProcesses;
    final transport = chf.platformChannelFactory(options.backend);
    final max = options.maxProcesses ?? transport.defaultMaxProcesses();
    if (max < 1 || min < 0 || min > max) {
      throw ArgumentError(
        'invalid pool size: minProcesses=$min maxProcesses=$max',
      );
    }
    final location = options.workerLocation;
    final pool = WorkerPool._(
      options,
      max,
      startupTimeout,
      transport.isolation,
      open ?? () => transport.open(workerLocation: location),
    );
    final channels = await pool._startAll(
      options._initialWorkers(transport.isolation),
    );
    for (final channel in channels) {
      pool._idleWorkers.add(_newWorker(pool, channel));
    }
    pool._liveWorkers = channels.length;
    workerDelta(channels.length, channels.length);

    return pool;
  }

  /// Dedicates a worker to the caller until its lease is released.
  ///
  /// Throws [TimeoutException] when no slot becomes available before
  /// [PoolOptions.checkoutTimeout], [StateError] after [close], and
  /// [MontyCrashedError] when a new worker misses [_startupTimeout].
  Future<WorkerLease> acquire() async {
    final waited = Stopwatch()..start();
    _releaseBarrier.acquisitions++;
    try {
      _checkPoolOpen(this);
      final (worker, outcome) = await _acquireWorker(waited);
      _admitAcquiredWorker(this, worker);
      TelemetryMetrics.checkout.duration(waited, outcome.name);

      return WorkerLease._(this, worker);
    } on Object catch (error) {
      _recordCheckoutFailure(waited, error);
      rethrow;
    } finally {
      _releaseBarrier.acquisitions--;
      _releaseBarrier.check(this);
    }
  }

  /// Refuses new checkouts and asks idle workers to exit, waiting for them
  /// (upstream's `Pool::close`).
  ///
  /// Returns without waiting for checked-out workers, or for an [acquire]
  /// already started, which still completes, served by a worker released
  /// meanwhile or a new one. A worker released with no [acquire] waiting is
  /// killed. Idempotent.
  Future<void> close() => _closing ??= _close().timeout(
    runtimeCloseLimit,
    onTimeout: () {
      return;
    },
  );

  Future<void> _close() async {
    final clock = Stopwatch()..start();
    _closed = true;
    _refill.stop();
    _releaseBarrier.check(this);
    final idle = [..._idleWorkers];
    _idleWorkers.clear();
    workerDelta(0, -idle.length);
    for (final _ in idle) {
      TelemetryMetrics.terminated.attribute(1, 'reason', 'closed');
    }
    await Future.wait([for (final worker in idle) _closeWorker(worker, clock)]);
  }

  /// Starts [count] workers; if one fails, cancels the rest, closes the
  /// ready ones, and rethrows the first failure.
  Future<List<MontyChannel>> _startAll(int count) async {
    final handles = _openEach(_open, count);
    final waiting = {...handles};
    final ready = <MontyChannel>[];
    final closing = <Future<void>>[];
    (Object, StackTrace)? failure;

    Future<void> settle(SpawnHandle handle) async {
      try {
        final channel = await _ready(handle);
        waiting.remove(handle);
        if (failure == null) {
          ready.add(channel);
        } else {
          closing.add(_closeSafely(channel));
        }
      } on Object catch (error, stack) {
        waiting.remove(handle);
        if (failure != null) {
          return;
        }
        failure = (error, stack);
        _abortStartup(waiting, ready, closing);
      }
    }

    await Future.wait([for (final handle in handles) settle(handle)]);
    await Future.wait(closing);
    if (failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }

    return ready;
  }

  /// [handle]'s channel, or [MontyCrashedError] once [_startupTimeout] passes,
  /// after cancelling it.
  Future<MontyChannel> _ready(SpawnHandle handle) => handle.ready.timeout(
    _startupTimeout,
    onTimeout: () {
      _cancelSafely(handle);
      throw crashedError(
        CrashCause.killed,
        detail: 'the worker was not ready within $_startupTimeout',
      );
    },
  );

  /// Waits for a worker slot or the checkout deadline.
  Future<void> _waitForSlot(Stopwatch waited) async {
    final waiter = Completer<void>();
    _waiters.add(waiter);
    final limit = options.checkoutTimeout;
    if (limit == null) return waiter.future;
    final left = limit - waited.elapsed;
    final timer = Timer(left.isNegative ? Duration.zero : left, () {
      if (waiter.isCompleted) return;
      _waiters.remove(waiter);
      waiter.completeError(_CheckoutTimeout(limit), StackTrace.current);
    });
    try {
      await waiter.future;
    } finally {
      timer.cancel();
    }
  }

  /// A worker left the pool: its slot is free, and the longest waiter
  /// retries.
  void _releaseSlot() {
    _liveWorkers--;
    workerDelta(-1, 0);
    _releaseBarrier.check(this);
    if (_waiters.isNotEmpty) _waiters.removeFirst().complete();
    _refill.replenish(this);
  }

  /// Takes back a worker whose `Reset` succeeded: idle again, or retired
  /// when it reached `maxCheckoutsPerWorker`, or when the pool is closed and
  /// no [acquire] waits for it.
  void _takeBack(
    _Worker worker,
    _LeaseDisposal disposal, {
    bool forceRetire = false,
  }) {
    final max = options.maxCheckoutsPerWorker;
    final unwanted = forceRetire || (_closed && _waiters.isEmpty);
    if (unwanted || (max != null && worker.served >= max)) {
      _retireChannel(worker.channel, disposal.retired);
      TelemetryMetrics.terminated.attribute(
        1,
        'reason',
        unwanted ? 'closed' : 'recycled',
      );
      unawaited(_releaseWhenConfirmed(this, disposal.released.future));
    } else {
      _idleWorkers.add(worker);
      disposal.returned();
      workerDelta(0, 1);
      if (_waiters.isNotEmpty) _waiters.removeFirst().complete();
    }
  }
}

/// Release evidence and shutdown for the internal pool's callers.
extension WorkerPoolRelease on WorkerPool {
  /// Completes after close and confirmed release of every owned worker.
  Future<void> get resourceRelease => _releaseBarrier.released.future;

  /// Refuses pending acquisitions and waits for all owned workers to release.
  Future<void> release() => _releaseBarrier.release(this);
}

final class _ReleaseBarrier {
  final released = Completer<void>();
  int acquisitions = 0;
  bool releasing = false;

  Future<void> release(WorkerPool pool) {
    releasing = true;
    while (pool._waiters.isNotEmpty) {
      pool._waiters.removeFirst().complete();
    }
    if (pool._closing == null) {
      pool.close().ignore();
    } else {
      pool._close().ignore();
    }

    return released.future;
  }

  void check(WorkerPool pool) {
    if (pool._closed &&
        pool._liveWorkers == 0 &&
        acquisitions == 0 &&
        !released.isCompleted) {
      released.complete();
    }
  }
}

// Internal pool settings support test fixtures.
// ignore: exports
/// How a [WorkerPool] is sized and bounded (upstream `PoolConfig`).
final class PoolOptions {
  /// The pool's settings; see each field.
  const PoolOptions({
    this.backend = MontyBackend.platformDefault,
    this.minProcesses = 1,
    this.maxProcesses,
    this.checkoutTimeout,
    this.requestTimeout,
    this.maxCheckoutsPerWorker = _defaultMaxCheckoutsPerWorker,
    this.feedDurationLimitGrace = defaultDurationLimitGrace,
    this.turnDurationLimitGrace = defaultDurationLimitGrace,
    this.workerLocation,
  });

  /// The default parent-side grace for duration limits.
  @visibleForTesting
  static const Duration defaultDurationLimitGrace = Duration(seconds: 1);

  /// The transport fixed for this pool.
  final MontyBackend backend;

  /// Workers started eagerly outside FFI and wasm, with a minimum of zero.
  final int minProcesses;

  /// The maximum number of live workers.
  ///
  /// Null selects the platform default. A value must be at least one and at
  /// least [minProcesses]. Native uses processor count. Web uses reported
  /// hardware concurrency and falls back to four. That default can be smaller
  /// than the minimum, so callers must set this field explicitly on such a
  /// host.
  final int? maxProcesses;

  /// The wait for a worker slot.
  ///
  /// Null waits forever, and a set duration must be non-negative.
  final Duration? checkoutTimeout;

  /// How long one protocol turn may take.
  ///
  /// Null is unbounded. The duration must be non-negative and also applies to
  /// Configure and Reset turns.
  final Duration? requestTimeout;

  /// Checkouts served before retirement, from 0 through 2^32 - 1.
  ///
  /// The default is 1,000. Zero retires on first release.
  /// Null disables recycling.
  final int? maxCheckoutsPerWorker;

  /// Parent-side grace for the remaining feed duration.
  ///
  /// The default is one second. Null removes the parent's guard for the feed
  /// limit, and a set duration must be non-negative.
  final Duration? feedDurationLimitGrace;

  /// Parent-side grace for the turn duration.
  ///
  /// The default is one second. Null removes the parent's guard for the turn
  /// limit, and a set duration must be non-negative.
  final Duration? turnDurationLimitGrace;

  /// The executable path, web asset base or FFI library path.
  final String? workerLocation;

  /// In-process transports start lazily, so only isolated workers prestart.
  ///
  /// The resolved transport decides, because the default resolves to FFI on
  /// iOS.
  int _initialWorkers(Isolation isolation) => switch (isolation) {
    Isolation.none || Isolation.wasm => 0,
    Isolation.process || Isolation.webWorker => minProcesses,
  };

  /// Throws [ArgumentError] for a setting upstream's constructor refuses,
  /// in its order and with its message: a negative [minProcesses] or
  /// [maxProcesses] (its `usize` extraction's `OverflowError`),
  /// [maxCheckoutsPerWorker] outside 0..2^32-1 (`u32`), then a negative
  /// duration (`duration_from_secs`'s `ValueError`).
  void _validate() {
    for (final (value, name) in [
      (minProcesses, 'minProcesses'),
      (maxProcesses, 'maxProcesses'),
    ]) {
      if (value != null && value < 0) {
        throw ArgumentError.value(
          value,
          name,
          "can't convert negative int to unsigned",
        );
      }
    }
    final recycle = maxCheckoutsPerWorker;
    if (recycle != null && (recycle < 0 || recycle > _maxU32)) {
      throw ArgumentError.value(
        recycle,
        'maxCheckoutsPerWorker',
        'number too ${recycle < 0 ? 'small' : 'large'} to fit in target type',
      );
    }
    _duration(checkoutTimeout, 'checkoutTimeout', 'checkout_timeout');
    _duration(requestTimeout, 'requestTimeout', 'request_timeout');
    _duration(
      feedDurationLimitGrace,
      'feedDurationLimitGrace',
      'feed_duration_limit_grace',
    );
    _duration(
      turnDurationLimitGrace,
      'turnDurationLimitGrace',
      'turn_duration_limit_grace',
    );
  }
}

const int _defaultMaxCheckoutsPerWorker = 1000;

/// `u32::MAX`.
const int _maxU32 = 0xFFFFFFFF;

/// Throws upstream's `duration_from_secs` refusal of [value], the argument
/// [name] (upstream's [upstreamName]).
void _duration(Duration? value, String name, String upstreamName) {
  final refusal = value == null ? null : durationRefusal(value);
  if (refusal != null) {
    throw ArgumentError.value(value, name, 'invalid $upstreamName: $refusal');
  }
}

StateError _closedError() => StateError('the monty pool is closed');

/// [count] starts from [open]; if [open] throws, cancels the ones already
/// made and rethrows.
List<SpawnHandle> _openEach(OpenChannel open, int count) {
  final handles = <SpawnHandle>[];
  try {
    for (var i = 0; i < count; i++) {
      handles.add(open());
    }
  } on Object {
    handles.forEach(_cancelSafely);
    rethrow;
  }

  return handles;
}

void _abortStartup(
  Set<SpawnHandle> waiting,
  List<MontyChannel> ready,
  List<Future<void>> closing,
) {
  [...waiting].forEach(_cancelSafely);
  for (final channel in ready) {
    closing.add(_closeSafely(channel));
  }
  ready.clear();
}

void _cancelSafely(SpawnHandle handle) {
  try {
    handle.cancel();
  } on Object {
    return;
  }
}

Future<void> _closeSafely(MontyChannel channel) async {
  try {
    await _closeChannel(channel, sessionCloseLimit);
  } on Object {
    return;
  }
}

/// Owns a reserved slot until startup succeeds or release is confirmed.
final class _PoolSpawn {
  _PoolSpawn(this._pool, [this._onFailure]);

  final void Function()? _onFailure;

  final WorkerPool _pool;
  bool _released = true;
  bool _failed = false;

  Future<MontyChannel> start() async {
    try {
      final handle = _pool._open();
      if (handle is PendingSpawn) {
        _released = false;
        unawaited(_observeRelease(handle));
      }

      return await _pool._ready(handle);
    } on Object {
      _failed = true;
      _onFailure?.call();
      if (_released) _pool._releaseSlot();
      rethrow;
    }
  }

  Future<void> _observeRelease(PendingSpawn handle) async {
    await handle.resourceRelease;
    _released = true;
    if (_failed) _pool._releaseSlot();
  }
}

final class _Worker {
  _Worker(this.id, this.channel);

  final int id;
  final MontyChannel channel;

  /// A refill remains provisional through its first event-loop turn.
  bool startingRefill = false;

  /// Checkouts whose `Reset` succeeded (upstream `checkouts_served`).
  int served = 0;
}

// This internal lease type supports pool lifecycle tests.
// ignore: exports
/// One checkout's hold on a worker and its pool slot.
///
/// The lease ends once, and confirmed return or retirement frees its slot.
final class WorkerLease {
  WorkerLease._(this._pool, this._worker)
    : _metrics = telemetryBridge == null ? null : SessionMetrics();

  /// The first fatal transport or Reset failure for this checkout.
  Object? firstFailure;

  final SessionMetrics? _metrics;
  final WorkerPool _pool;
  final _Worker _worker;
  final _disposal = _LeaseDisposal();
  bool _isReleased = false;
  Future<void>? _releasing;
  Timer? _resetTimer;

  /// The host callbacks running under this lease right now.
  int _inFlight = 0;

  /// The worker's channel. Throws [StateError] once the lease has ended:
  /// the worker may then serve another lease.
  MontyChannel get channel {
    if (_isReleased) throw StateError('this worker lease has been released');

    return _worker.channel;
  }

  /// The worker's pool-unique id; a reused worker keeps it.
  @visibleForTesting
  int get workerId => _worker.id;

  /// The worker's process id; null on the web, and once the lease has
  /// ended.
  int? get pid =>
      _isReleased ? null : chf.platformChannelFactory().pid(_worker.channel);

  /// Whether the lease has ended.
  bool get isReleased => _isReleased;

  /// Whether retirement observation failed without confirming release.
  bool get releaseEvidenceUnavailable => _disposal.unavailable;

  /// Resets and returns the worker to the pool, or kills it on failure.
  ///
  /// Reset uses [PoolOptions.requestTimeout] and waits without a bound when
  /// that setting is null. A prior [kill] makes this call complete normally.
  /// Repeated calls share one result. A closed pool skips Reset and kills the
  /// worker unless an acquisition is waiting.
  Future<void> release() => _releasing ??= _release();

  /// Kills the worker and keeps its slot until retirement is confirmed.
  void kill({String reason = 'abandoned', String outcome = 'abandoned'}) {
    if (_isReleased) return;
    firstFailure ??= crashedError(
      CrashCause.killed,
      detail: 'monty worker killed: $reason',
    );
    _retire(reason: reason, outcome: outcome);
  }

  /// Supplies the stable signal for confirmed return or retirement.
  void observeDisposal(
    void Function(Future<void>) observe, {
    void Function()? onUnavailable,
  }) {
    observe(_disposal.released.future);
    unawaited(_observeUnavailable(_disposal, onUnavailable));
  }
}

/// Runs host code [body] in a zone that carries [lease], counted in flight.
R runHostCallback<R>(WorkerLease lease, R Function() body) {
  lease._inFlight++;
  final R result;
  try {
    result = runZoned(body, zoneValues: {lease._pool: lease});
  } on Object {
    lease._inFlight--;
    rethrow;
  }
  if (result is Future) {
    _endInFlight(lease, result);

    return result;
  }
  lease._inFlight--;

  return result;
}

/// Ends [lease]'s in-flight count when [future] completes.
void _endInFlight(WorkerLease lease, Future<Object?> future) {
  future.whenComplete(() {
    lease._inFlight--;
  }).ignore();
}

/// Whether the current zone carries a callback of [pool] that is in flight.
bool _reentrant(WorkerPool pool) {
  final lease = Zone.current[pool];
  if (lease is! WorkerLease) return false;
  if (lease.isReleased) return false;

  return lease._inFlight > 0;
}

extension on WorkerLease {
  void _retire({required String reason, required String outcome}) {
    _isReleased = true;
    _resetTimer?.cancel();
    _retireChannel(_worker.channel, _disposal.retired);
    TelemetryMetrics.terminated.attribute(1, 'reason', reason);
    _metrics?.finish(outcome);
    unawaited(_releaseWhenConfirmed(_pool, _disposal.released.future));
  }

  void _expireReset(Duration limit) {
    firstFailure ??= TimeoutException('Reset exceeded request timeout', limit);
    kill(reason: 'reset_timeout', outcome: 'error');
  }

  Future<void> _release() async {
    if (_isReleased) return;
    // A closed pool keeps no idle worker: unless an acquire waits for this
    // one, there is nothing to Reset for.
    if (_pool._closed && _pool._waiters.isEmpty) {
      _retire(reason: 'closed', outcome: 'ok');

      return;
    }
    final worker = _worker;
    final limit = _pool.options.requestTimeout;
    final timer = _resetTimer = limit == null
        ? null
        : Timer(limit, () => _expireReset(limit));
    try {
      final reply = await worker.channel.turn(
        pb.ParentRequest(reset: pb.Reset()),
      );
      _checkReset(reply);
    } on Object catch (error) {
      if (_isReleased) return;
      firstFailure ??= error;
      kill(reason: 'discarded', outcome: 'error');

      rethrow;
    } finally {
      timer?.cancel();
    }
    if (_isReleased) return;
    _returnWorker(this, worker);
  }
}

/// Marks [lease] released and gives [worker] back to its pool.
void _returnWorker(WorkerLease lease, _Worker worker) {
  lease._isReleased = true;
  worker.served++;
  lease._pool._takeBack(worker, lease._disposal);
  lease._metrics?.finish('ok');
}

void _checkReset(pb.ChildEvent reply) {
  final kind = reply.whichKind();
  if (kind != pb.ChildEvent_Kind.ok) {
    throw StateError('unexpected reply to Reset: $kind');
  }
}

final class _LeaseDisposal {
  final failed = Completer<void>();
  bool unavailable = false;
  final released = Completer<void>();

  void returned() {
    if (!released.isCompleted) released.complete();
  }

  void retired(MontyChannel channel) => unawaited(_confirmRetirement(channel));

  Future<void> _confirmRetirement(MontyChannel channel) async {
    try {
      await _retirementEvidence(channel);
      returned();
    } on Object {
      unavailable = true;
      if (!failed.isCompleted) failed.complete();

      return;
    }
  }
}

void _retireChannel(
  MontyChannel channel,
  void Function(MontyChannel) onRetired,
) {
  try {
    channel.kill();
  } on Object {
    return;
  } finally {
    onRetired(channel);
  }
}

enum _Checkout { idle, spawned, waited }

extension on WorkerPool {
  Future<void> _closeWorker(_Worker worker, Stopwatch clock) async {
    final left = runtimeCloseLimit - clock.elapsed;
    final limit = left.isNegative ? Duration.zero : left;
    final channel = worker.channel;
    final cleanup = _closeIdle(channel, limit);
    final release = _idleRelease(channel, cleanup);
    final observed = _releaseWhenConfirmed(this, release);
    await Future.wait([
      cleanup.timeout(limit, onTimeout: channel.kill),
      observed,
    ]);
  }

  Future<(_Worker, _Checkout)> _acquireWorker(Stopwatch clock) async {
    var waited = false;
    for (;;) {
      if (_releaseBarrier.releasing) throw _closedError();
      final (reused, removed) = _takeIdle();
      final spawn = reused == null && _liveWorkers < _maxProcesses;
      if (spawn) _liveWorkers++;
      workerDelta(spawn ? 1 : 0, -removed);
      if (reused != null) {
        return (reused, waited ? _Checkout.waited : _Checkout.idle);
      }
      if (spawn) {
        final worker = _newWorker(this, await _PoolSpawn(this).start());

        return (worker, waited ? _Checkout.waited : _Checkout.spawned);
      }
      if (_reentrant(this)) {
        throw ReentrantPoolExhaustedError();
      }
      waited = true;
      await _waitForSlot(clock);
    }
  }

  (_Worker?, int) _takeIdle() {
    var removed = 0;
    while (_idleWorkers.isNotEmpty) {
      final worker = _idleWorkers.removeLast();
      removed++;
      if (worker.channel.isAlive) return (worker, removed);
      worker.channel.kill();
      unawaited(
        _releaseWhenConfirmed(this, _retirementEvidence(worker.channel)),
      );
      TelemetryMetrics.terminated.attribute(1, 'reason', 'died_idle');
    }

    return (null, removed);
  }
}

/// Distinguishes capacity exhaustion from a timeout raised by the spawner.
final class _CheckoutTimeout extends TimeoutException {
  _CheckoutTimeout(Duration limit)
    : super(
        'no monty worker became available within the checkout timeout',
        limit,
      );
}

Future<void> _retirementEvidence(MontyChannel channel) {
  if (channel case final ChannelReleaseEvidence evidence) {
    _closeChannel(channel, sessionCloseLimit).ignore();

    return evidence.resourceRelease;
  }

  return channel.close();
}

Future<void> _releaseWhenConfirmed(
  WorkerPool pool,
  Future<void> release,
) async {
  try {
    await release;
    pool._releaseSlot();
  } on Object {
    return;
  }
}

Future<void> _closeChannel(MontyChannel channel, Duration timeout) async {
  try {
    final cleanup = channel is ChannelReleaseEvidence
        ? channel.close(timeout: timeout)
        : channel.close();
    await cleanup.timeout(timeout, onTimeout: channel.kill);
  } on TimeoutException {
    channel.kill();
  }
}

Future<void> _closeIdle(MontyChannel channel, Duration limit) async {
  try {
    await (channel is ChannelReleaseEvidence
        ? channel.close(timeout: limit)
        : channel.close());
  } on Object {
    channel.kill();
    rethrow;
  }
}

Future<void> _idleRelease(MontyChannel channel, Future<void> cleanup) async {
  cleanup.ignore();
  if (channel is ChannelReleaseEvidence) {
    await channel.resourceRelease;
  } else {
    await cleanup;
  }
}

void _admitAcquiredWorker(WorkerPool pool, _Worker worker) {
  if (!pool._releaseBarrier.releasing) return;
  final disposal = _LeaseDisposal();
  pool._takeBack(worker, disposal);
  final error = _closedError();
  throw error;
}

Future<void> _observeUnavailable(
  _LeaseDisposal disposal,
  void Function()? onUnavailable,
) async {
  if (onUnavailable == null) return;
  await disposal.failed.future;
  onUnavailable();
}

void _checkPoolOpen(WorkerPool pool) {
  if (!pool._closed) return;
  final error = _closedError();
  throw error;
}

void _recordCheckoutFailure(Stopwatch waited, Object error) => TelemetryMetrics
    .checkout
    .duration(waited, error is _CheckoutTimeout ? 'exhausted' : 'error');
