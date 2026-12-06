/// The pool of workers behind sessions: upstream's `AsyncMonty`, public as
/// [Monty].
///
/// [startMonty], [withMonty] and the [MontyInternal] extension take the
/// settings as internal records ([PoolOptions], [SessionConfig]) for tests
/// and harnesses. The public show list leaves them out.
library;

import 'dart:async';

import 'package:dart_monty/src/core/diagnostic_format.dart';
import 'package:dart_monty/src/core/host_answers.dart' show ModuleRegistration;
import 'package:dart_monty/src/core/host_bindings.dart';
import 'package:dart_monty/src/core/monty_session.dart';
import 'package:dart_monty/src/core/os_policy.dart';
import 'package:dart_monty/src/core/proto_session.dart';
import 'package:dart_monty/src/core/reentrant_pool_exhausted_error.dart';
import 'package:dart_monty/src/core/resource_limits.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/protocol/monty_error.dart';

/// Owns Python workers and dedicates one to each checked-out session.
///
/// Live workers keep the Dart process alive, and finalizers are not
/// guaranteed. Every pool and session therefore needs an explicit close. A
/// busy native worker can survive an unclosed parent until its duration limit,
/// while an idle worker exits at standard-input EOF.
///
/// HOST MODULES. The `externalModules` parameter of [Monty.checkout] and
/// [Monty.withSession] has type `Map<String, ModuleRegistration>?` and holds
/// the modules an `import` asks for, by name. The
/// very map is kept and read live, so an entry added, replaced or removed
/// after the session opened is seen by the next import or module call.
/// Entries use [ModuleRegistration.module] or
/// [ModuleRegistration.factory]. The driver awaits a factory future before
/// answering the import or call that needs the module.
///
/// A factory runs once per session: a factory that succeeds is installed and
/// cached, and it serves every later import, call and resume, whatever the
/// map holds by then. A factory that throws or whose future fails is not
/// installed: the failure is answered where it happened, and the next
/// request runs the factory again. A direct entry is never cached:
/// the map is read live, so a replaced entry is seen by the next request and
/// a removed one is not found. A session reset, or a session restored from a
/// dump, starts the factories over: the map is kept, and the next request
/// runs the factory again.
///
/// The module a factory built is installed before its attributes are
/// converted, so a value the sandbox cannot hold is refused late and the
/// refusal does not undo the installation.
///
/// Nothing is checked when the map is given: the name is checked when a
/// request reaches it. A name that is not an identifier, or
/// one the sandbox provides itself, is refused with `ValueError`. A missing
/// name raises `ModuleNotFoundError` in the sandbox.
///
/// The module itself is `ExternalModule`. The rules the sandbox follows for
/// an import, a module call and a factory are in
/// `docs/limitations/upstream-divergences.md`.
///
/// This sample uses `example/core/01_one_shot.dart`.
///
/// ```dart
/// await Monty.withPool(
///   (pool) => pool.withSession((session) => session.feedRun('2 ** 10')),
/// );
/// ```
final class Monty {
  Monty._(this._pool);

  final WorkerPool _pool;
  final Set<WorkerLease> _opening = {};
  bool _releasing = false;

  /// The isolation provided by this pool's transport.
  ///
  /// Reports [Isolation.process] for a process worker,
  /// [Isolation.webWorker] for a browser worker, [Isolation.none] for FFI,
  /// or [Isolation.wasm] for a native wasm instance.
  /// The value is fixed at startup, including for an empty pool.
  /// With [Isolation.none], [checkout] requires
  /// [ResourceLimits.maxFeedDuration] or [ResourceLimits.maxTurnDuration]
  /// and throws [ArgumentError]
  /// if both are absent. FFI has soft memory checks only. Callers requiring
  /// hard memory bounds must select process or browser workers.
  Isolation get isolation => _pool.isolation;

  /// Starts a pool, pre-warming [minProcesses] workers except on FFI.
  ///
  /// The [backend] is fixed for the pool. Unsupported selections
  /// throw [MontyBackendException] before worker creation. For FFI,
  /// [workerLocation] is a native library path. FFI checkouts require
  /// an explicit feed or turn duration in ResourceLimits. FFI memory and
  /// duration limits are cooperative. Memory accounting includes other
  /// native sessions.
  ///
  /// Invalid settings fail with [ArgumentError] before any worker starts. If
  /// an initial worker cannot be located, spawned, or readied within 30
  /// seconds, the pool cancels the other spawns, closes ready workers, and
  /// throws `MontyCrashedError` with the cause.
  ///
  /// Workers recycle after 1,000 checkouts by default. An explicit null
  /// disables recycling. An explicit count sets the retirement limit.
  ///
  /// [checkoutTimeout] bounds the wait for a free worker. Null waits forever.
  ///
  /// A host callback that checks out from this same pool while every worker
  /// is held throws [ReentrantPoolExhaustedError] at once instead of waiting
  /// for [checkoutTimeout]. The refusal is immediate even when another task
  /// may free a worker soon.
  static Future<Monty> start({
    int minProcesses = 1,
    int? maxProcesses,
    Duration? checkoutTimeout,
    String? workerLocation,
    MontyBackend backend = MontyBackend.platformDefault,
    Duration? requestTimeout,
    int? maxCheckoutsPerWorker = _defaultMaxCheckoutsPerWorker,
    Duration? feedDurationLimitGrace = const Duration(seconds: 1),
    Duration? turnDurationLimitGrace = const Duration(seconds: 1),
  }) => startMonty(
    PoolOptions(
      backend: backend,
      minProcesses: minProcesses,
      maxProcesses: maxProcesses,
      checkoutTimeout: checkoutTimeout,
      requestTimeout: requestTimeout,
      maxCheckoutsPerWorker: maxCheckoutsPerWorker,
      feedDurationLimitGrace: feedDurationLimitGrace,
      turnDurationLimitGrace: turnDurationLimitGrace,
      workerLocation: workerLocation,
    ),
  );

  /// Runs a body with a pool and closes the pool afterward.
  ///
  /// The settings and [workerLocation] follow [start].
  ///
  /// The helper closes only the pool. The body still owns every checked-out
  /// session and must close it.
  ///
  /// A callback on this pool that checks out while every worker is held
  /// throws [ReentrantPoolExhaustedError].
  static Future<T> withPool<T>(
    FutureOr<T> Function(Monty monty) body, {
    int minProcesses = 1,
    int? maxProcesses,
    Duration? checkoutTimeout,
    String? workerLocation,
    MontyBackend backend = MontyBackend.platformDefault,
    Duration? requestTimeout,
    int? maxCheckoutsPerWorker = _defaultMaxCheckoutsPerWorker,
    Duration? feedDurationLimitGrace = const Duration(seconds: 1),
    Duration? turnDurationLimitGrace = const Duration(seconds: 1),
  }) => withMonty(
    body,
    PoolOptions(
      backend: backend,
      minProcesses: minProcesses,
      maxProcesses: maxProcesses,
      checkoutTimeout: checkoutTimeout,
      requestTimeout: requestTimeout,
      maxCheckoutsPerWorker: maxCheckoutsPerWorker,
      feedDurationLimitGrace: feedDurationLimitGrace,
      turnDurationLimitGrace: turnDurationLimitGrace,
      workerLocation: workerLocation,
    ),
  );

  /// Dedicates one worker to a new session.
  ///
  /// A callback on this pool throws [ReentrantPoolExhaustedError] if full.
  ///
  /// An FFI pool requires [limits] with a feed or turn duration. Missing
  /// durations throw [ArgumentError] before worker acquisition.
  ///
  /// `checkoutTimeout` from pool startup bounds only the wait for a slot. A
  /// new worker has a separate 30-second startup deadline, and the Configure
  /// turn uses `requestTimeout`, with no bound when that setting is null. A
  /// checkout timeout throws [TimeoutException]. This pool throws [StateError]
  /// after [close]. An unknown IANA zone throws [ArgumentError] before a
  /// worker is taken. The worker type checks under `maxFeedDuration`, so
  /// untrusted source needs a feed duration limit. A worker that dies during
  /// Configure produces `MontyCrashedError`, while a Configure refusal retains
  /// its worker error.
  ///
  /// [externalModules] holds the modules an `import` asks for, by name: the
  /// very map is kept and read live. Entries use [ModuleRegistration.module]
  /// or [ModuleRegistration.factory]. A factory that succeeds is cached for
  /// the session, whatever
  /// the map holds by then. One that fails is not cached, so it runs again.
  Future<MontySession> checkout({
    String scriptName = 'main.py',
    ResourceLimits? limits,
    OsPolicy? osPolicy,
    Map<String, ModuleRegistration>? externalModules,
    HostBindings? hostBindings,
    bool typeCheck = false,
    String? typeCheckStubs,
    DiagnosticFormat? typeCheckFormat,
    bool typeCheckColor = false,
    int? assertMessageAnnotations,
    Duration? printFlushInterval,
  }) => checkoutWith(
    SessionConfig(
      scriptName: scriptName,
      limits: limits,
      typeCheck: typeCheck,
      typeCheckStubs: typeCheckStubs,
      typeCheckFormat: typeCheckFormat?.wireName,
      typeCheckColor: typeCheckColor,
      assertMessageAnnotations: assertMessageAnnotations,
      printFlushInterval: printFlushInterval,
      osPolicy: osPolicy,
      externalModules: externalModules,
      hostBindings: hostBindings,
    ),
  );

  /// Runs a body with a checked-out session and closes the session afterward.
  ///
  /// [externalModules] holds the modules an `import` asks for, by name: the
  /// very map is kept and read live. Entries use [ModuleRegistration.module]
  /// or [ModuleRegistration.factory]. A factory that succeeds is cached for
  /// the session, whatever
  /// the map holds by then. One that fails is not cached, so it runs again.
  Future<T> withSession<T>(
    FutureOr<T> Function(MontySession session) body, {
    String scriptName = 'main.py',
    ResourceLimits? limits,
    OsPolicy? osPolicy,
    Map<String, ModuleRegistration>? externalModules,
    HostBindings? hostBindings,
    bool typeCheck = false,
    String? typeCheckStubs,
    DiagnosticFormat? typeCheckFormat,
    bool typeCheckColor = false,
    int? assertMessageAnnotations,
    Duration? printFlushInterval,
  }) => withSessionWith(
    body,
    SessionConfig(
      scriptName: scriptName,
      limits: limits,
      typeCheck: typeCheck,
      typeCheckStubs: typeCheckStubs,
      typeCheckFormat: typeCheckFormat?.wireName,
      typeCheckColor: typeCheckColor,
      assertMessageAnnotations: assertMessageAnnotations,
      printFlushInterval: printFlushInterval,
      osPolicy: osPolicy,
      externalModules: externalModules,
      hostBindings: hostBindings,
    ),
  );

  /// Refuses new checkouts and closes idle workers.
  ///
  /// Open sessions and checkouts already waiting continue, and this call does
  /// not await or close them. A later session close resets its worker for an
  /// existing waiter or kills it when no waiter remains.
  Future<void> close() => _pool.close();

  /// Confirms release of every worker after close, including pending starts.
  Future<void> get resourceRelease => _pool.resourceRelease;

  /// Refuses pending checkouts and waits for every worker to release.
  /// Existing sessions remain caller-owned and must close before this settles.
  Future<void> release() {
    _releasing = true;
    for (final lease in _opening) {
      lease.kill(reason: 'closed', outcome: 'ok');
    }

    return _pool.release();
  }
}

/// Starts a [Monty] as [options] say, with [open] in place of the
/// platform's channel factory: for tests, and for harnesses that must see
/// each worker. Internal: the public show list leaves it out.
Future<Monty> startMonty(
  PoolOptions options, {
  OpenChannel? open,
  // _crash_recovery.dart supplies a bounded startup deadline.
  // ignore: never-passed-parameters
  Duration startupTimeout = WorkerPool.defaultStartupTimeout,
}) async => Monty._(await WorkerPool.start(options, open, startupTimeout));

/// [Monty.withPool] with its settings as one record. Internal.
// pool_session_web_test.dart calls this scoped pool helper.
// ignore: unnecessarily-public-code
Future<T> withMonty<T>(
  FutureOr<T> Function(Monty monty) body, [
  // pool_session_web_test.dart calls this scoped pool helper.
  // ignore: unnecessary-optional-parameters
  PoolOptions options = const PoolOptions(),
]) async {
  final monty = await Monty.start(
    minProcesses: options.minProcesses,
    maxProcesses: options.maxProcesses,
    checkoutTimeout: options.checkoutTimeout,
    workerLocation: options.workerLocation,
    backend: options.backend,
    requestTimeout: options.requestTimeout,
    maxCheckoutsPerWorker: options.maxCheckoutsPerWorker,
    feedDurationLimitGrace: options.feedDurationLimitGrace,
    turnDurationLimitGrace: options.turnDurationLimitGrace,
  );
  try {
    return await body(monty);
  } finally {
    await monty.close();
  }
}

/// Members of [Monty] that are internal: the public show list leaves this
/// extension out, so only code that imports this library sees them.
extension MontyInternal on Monty {
  /// [Monty.checkout] with its settings as one record.
  // record_core_dump_fixture.dart calls this checkout helper.
  // ignore: unnecessarily-public-code
  Future<MontySession> checkoutWith([
    // record_core_dump_fixture.dart omits checkout options.
    // ignore: unnecessary-optional-parameters
    SessionConfig options = const SessionConfig(),
  ]) async {
    options.validate();
    _validateCheckoutBackend(_pool.options.backend, options);
    final lease = await _pool.acquire();
    _trackOpeningLease(this, lease);
    try {
      return await _openCheckout(this, lease, options);
    } on MontyCrashedError {
      if (_releasing) throw StateError('the monty pool is released');
      rethrow;
    } finally {
      _opening.remove(lease);
    }
  }

  /// [Monty.withSession] with its settings as one record.
  // _crash_recovery.dart calls this scoped session helper.
  // ignore: unnecessarily-public-code
  Future<T> withSessionWith<T>(
    FutureOr<T> Function(MontySession session) body, [
    // _crash_recovery.dart calls this scoped session helper.
    // ignore: unnecessary-optional-parameters
    SessionConfig options = const SessionConfig(),
  ]) async {
    options.validate();
    final session = await checkout(
      scriptName: options.scriptName,
      limits: options.limits,
      osPolicy: options.osPolicy,
      externalModules: options.externalModules,
      hostBindings: options.hostBindings,
      typeCheck: options.typeCheck,
      typeCheckStubs: options.typeCheckStubs,
      typeCheckFormat: diagnosticFormatOf(options.typeCheckFormat),
      typeCheckColor: options.typeCheckColor,
      assertMessageAnnotations: options.assertMessageAnnotations,
      printFlushInterval: options.printFlushInterval,
    );
    try {
      return await body(session);
    } finally {
      await session.close();
    }
  }

  /// Idle workers now (upstream `idle_workers`). Diagnostics and tests:
  /// stale once returned.
  // pool_capacity_test.dart checks idle worker ownership.
  // ignore: unnecessarily-public-code
  int get idleWorkers => _pool.idleWorkers;

  /// Slots taken now: idle, checked-out and starting workers. Diagnostics
  /// and tests: stale once returned.
  // _crash_recovery.dart checks released worker slots.
  // ignore: unnecessarily-public-code
  int get liveWorkers => _pool.liveWorkers;
}

void _validateCheckoutBackend(MontyBackend backend, SessionConfig options) {
  final limits = options.limits ?? const ResourceLimits();
  if (backend == MontyBackend.ffi &&
      limits.maxFeedDuration == null &&
      limits.maxTurnDuration == null) {
    throw ArgumentError(
      'FFI requires maxFeedDuration or maxTurnDuration in ResourceLimits.',
    );
  }
}

Future<MontySession> _openCheckout(
  Monty monty,
  WorkerLease lease,
  SessionConfig options,
) async {
  final session = await openPoolSession(lease, monty._pool.options, options);
  if (monty._releasing) {
    await session.closeBounded(Duration.zero);
    throw StateError('the monty pool is released');
  }

  return session;
}

void _trackOpeningLease(Monty monty, WorkerLease lease) {
  if (monty._releasing) {
    lease.kill(reason: 'closed', outcome: 'ok');
    throw StateError('the monty pool is released');
  }
  monty._opening.add(lease);
}

const int _defaultMaxCheckoutsPerWorker = 1000;
