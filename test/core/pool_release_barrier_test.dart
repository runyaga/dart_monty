import 'dart:async';

import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:test/test.dart';

import '../legacy/core/unit/worker/_scripted_channel.dart';

final class _HeldRelease implements ChannelReleaseEvidence {
  final inner = ScriptedChannel([
    (_) => [ok()],
    (_) => [ok()],
  ]);
  final closing = Completer<void>();
  final released = Completer<void>();

  @override
  bool get isAlive => inner.isAlive;

  @override
  Future<void> get resourceRelease => released.future;

  @override
  Future<void> close({Duration? timeout}) async {
    if (!closing.isCompleted) closing.complete();
  }

  @override
  void kill() => inner.kill();

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) => inner.turn(request, onPrint: onPrint);
}

final class _HeldConfigure extends _HeldRelease {
  _HeldConfigure({this.failOnKill = false});

  final bool failOnKill;
  final entered = Completer<void>();
  final configured = Completer<pb.ChildEvent>();

  @override
  void kill() {
    super.kill();
    if (failOnKill && entered.isCompleted && !configured.isCompleted) {
      configured.completeError(crashedError(CrashCause.killed));
    }
  }

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) {
    if (request.hasConfigure()) {
      entered.complete();
      return configured.future;
    }
    return super.turn(request, onPrint: onPrint);
  }
}

final class _CleanupOnly implements MontyChannel {
  final inner = _HeldRelease();

  @override
  bool get isAlive => inner.isAlive;

  @override
  Future<void> close() => inner.released.future;

  @override
  void kill() => inner.kill();

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) => inner.turn(request, onPrint: onPrint);
}

Future<void> _pending(Future<void> future) async {
  var done = false;
  unawaited(future.then((_) => done = true));
  await pumpEventQueue();
  expect(done, isFalse);
}

void main() {
  test(
    'release drains a worker returned after close before waiter resumes',
    () async {
      final channel = _HeldRelease();
      final pool = await WorkerPool.start(
        const PoolOptions(
          maxProcesses: 1,
          checkoutTimeout: Duration(seconds: 1),
        ),
        () => PendingSpawn((_) async => channel),
      );
      final lease = await pool.acquire();
      final waiting = expectLater(pool.acquire(), throwsStateError);
      final released = Completer<void>();
      lease.observeDisposal((evidence) {
        unawaited(evidence.then((_) => released.complete(pool.release())));
      });
      await pool.close();
      await lease.release();
      await pumpEventQueue();
      expect(pool.idleWorkers, 0);
      await channel.closing.future;
      await _pending(released.future);
      expect(pool.liveWorkers, 1);
      channel.released.complete();
      await released.future;
      await waiting;
      expect(pool.liveWorkers, 0);
    },
  );

  test(
    'release retires a pending Configure and refuses its late session',
    () async {
      final channel = _HeldConfigure();
      final pool = await startMonty(
        const PoolOptions(maxProcesses: 1),
        open: () => PendingSpawn((_) async => channel),
      );
      final opening = expectLater(pool.checkout(), throwsStateError);
      await channel.entered.future;
      final release = pool.release();
      await pumpEventQueue();
      expect(channel.inner.kills, 1);
      await _pending(release);
      channel.configured.complete(ok());
      channel.released.complete();
      await opening;
      await release;
      expect(pool.liveWorkers, 0);
    },
  );

  for (final releasing in [false, true]) {
    test(
      'Configure crash reports release refusal only during release: $releasing',
      () async {
        final channel = _HeldConfigure(failOnKill: true);
        final pool = await startMonty(
          const PoolOptions(maxProcesses: 1),
          open: () => PendingSpawn((_) async => channel),
        );
        final opening = expectLater(
          pool.checkout(),
          releasing ? throwsStateError : throwsA(isA<MontyCrashedError>()),
        );
        await channel.entered.future;
        if (releasing) {
          unawaited(pool.release());
        } else {
          channel.kill();
        }
        await channel.closing.future;
        await _pending(pool.resourceRelease);
        expect(pool.liveWorkers, 1);
        channel.released.complete();
        await opening;
        await pool.release();
        expect(pool.liveWorkers, 0);
      },
    );
  }

  test(
    'close contains unavailable idle evidence and retains ownership',
    () async {
      final channel = _HeldRelease();
      final pool = await startMonty(
        const PoolOptions(maxProcesses: 1),
        open: () => PendingSpawn((_) async => channel),
      );
      final closing = expectLater(pool.close(), completes);
      await channel.closing.future;
      channel.released.completeError(StateError('evidence unavailable'));
      await closing;
      await _pending(pool.resourceRelease);
      expect(pool.liveWorkers, 1);
    },
  );

  for (final release in [false, true]) {
    test('idle workers require evidence, release: $release', () async {
      final channels = [_HeldRelease(), _HeldRelease()];
      var index = 0;
      final pool = await startMonty(
        const PoolOptions(minProcesses: 2, maxProcesses: 2),
        open: () => PendingSpawn((_) async => channels[index++]),
      );
      final evidence = pool.resourceRelease;
      final closing = release ? pool.release() : pool.close();
      await Future.wait(channels.map((c) => c.closing.future));
      await _pending(closing);
      expect(pool.liveWorkers, 2);
      channels.first.released.complete();
      await _pending(evidence);
      expect(pool.liveWorkers, 1);
      channels.last.released.complete();
      await closing;
      await evidence;
      expect(pool.liveWorkers, 0);
      expect(pool.resourceRelease, same(evidence));
      expect(pool.release(), same(evidence));
    });
  }

  for (final fails in [false, true]) {
    test('release owns an in-flight startup, fails: $fails', () async {
      final started = Completer<MontyChannel>();
      final channel = _HeldRelease();
      final pool = await startMonty(
        const PoolOptions(minProcesses: 0, maxProcesses: 1),
        open: () => PendingSpawn((_) => started.future),
      );
      final acquiring = expectLater(pool.checkout(), throwsStateError);
      final release = pool.release();
      await _pending(release);
      expect(pool.liveWorkers, 1);
      if (fails) {
        started.completeError(StateError('startup failed'));
      } else {
        started.complete(channel);
        await channel.closing.future;
        await _pending(release);
        expect(channel.inner.kills, 1);
        expect(channel.inner.requests, isEmpty);
        expect(pool.liveWorkers, 1);
        channel.released.complete();
      }
      await acquiring;
      await release;
      expect(pool.liveWorkers, 0);
    });
  }

  test(
    'cancelled startup retains ownership until its late worker releases',
    () async {
      final started = Completer<MontyChannel>();
      final channel = _HeldRelease();
      final pool = await startMonty(
        const PoolOptions(minProcesses: 0, maxProcesses: 1),
        open: () => PendingSpawn((_) => started.future),
        startupTimeout: const Duration(milliseconds: 10),
      );
      final acquiring = expectLater(
        pool.checkout(),
        throwsA(isA<MontyCrashedError>()),
      );
      final release = pool.release();
      await acquiring;
      await _pending(release);
      expect(pool.liveWorkers, 1);
      started.complete(channel);
      await channel.closing.future;
      await _pending(release);
      expect(channel.inner.kills, 1);
      channel.released.complete();
      await release;
      expect(pool.liveWorkers, 0);
    },
  );

  test(
    'bounded close retains an idle worker without separate evidence',
    () async {
      final channel = _CleanupOnly();
      final pool = await startMonty(
        const PoolOptions(maxProcesses: 1),
        open: () => PendingSpawn((_) async => channel),
      );
      await pool.close().timeout(const Duration(seconds: 6));
      await _pending(pool.resourceRelease);
      expect(channel.inner.inner.kills, 1);
      expect(pool.liveWorkers, 1);
      channel.inner.released.complete();
      await pool.release();
      expect(pool.liveWorkers, 0);
    },
  );

  test('unavailable idle evidence leaves the barrier pending', () async {
    final channel = _HeldRelease();
    final pool = await startMonty(
      const PoolOptions(maxProcesses: 1),
      open: () => PendingSpawn((_) async => channel),
    );
    final release = pool.release();
    await channel.closing.future;
    channel.released.completeError(StateError('evidence unavailable'));
    await _pending(release);
    expect(pool.liveWorkers, 1);
  });

  test('release refuses a new checkout before invoking startup', () async {
    var starts = 0;
    final pool = await startMonty(
      const PoolOptions(minProcesses: 0, maxProcesses: 1),
      open: () {
        starts++;
        return PendingSpawn((_) async => _HeldRelease());
      },
    );
    final release = pool.release();
    await expectLater(pool.checkout(), throwsStateError);
    await release;
    expect(starts, 0);
  });

  test('release refuses capacity waiters and waits for a held lease', () async {
    final channel = _HeldRelease();
    final pool = await WorkerPool.start(
      const PoolOptions(minProcesses: 0, maxProcesses: 1),
      () => PendingSpawn((_) async => channel),
    );
    final lease = await pool.acquire();
    final waiting = expectLater(pool.acquire(), throwsStateError);
    final release = pool.release();
    await waiting;
    await _pending(release);
    await lease.release();
    await channel.closing.future;
    await _pending(release);
    channel.released.complete();
    await release;
    expect(pool.liveWorkers, 0);
  });

  test('release catches an idle acquisition before its continuation', () async {
    final channel = _HeldRelease();
    final pool = await WorkerPool.start(
      const PoolOptions(maxProcesses: 1),
      () => PendingSpawn((_) async => channel),
    );
    final acquiring = expectLater(pool.acquire(), throwsStateError);
    final release = pool.release();
    await channel.closing.future;
    await _pending(release);
    expect(channel.inner.kills, 1);
    channel.released.complete();
    await acquiring;
    await release;
    expect(pool.liveWorkers, 0);
  });
}
