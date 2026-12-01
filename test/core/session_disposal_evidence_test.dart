@TestOn('vm')
library;

import 'dart:async';

import 'package:dart_monty/dart_monty.dart';
import 'package:dart_monty/src/core/monty_session.dart';
import 'package:dart_monty/src/core/proto_session.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:test/test.dart';

import '../legacy/core/unit/worker/_scripted_channel.dart';

final class _RetiringChannel implements MontyChannel {
  _RetiringChannel(this.inner);

  final ScriptedChannel inner;
  final closeEntered = Completer<void>();
  final released = Completer<void>();

  @override
  bool get isAlive => inner.isAlive;

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) => inner.turn(request, onPrint: onPrint);

  @override
  void kill() => inner.kill();

  @override
  Future<void> close() {
    if (!closeEntered.isCompleted) closeEntered.complete();
    return released.future;
  }
}

void main() {
  for (final suspended in [false, true]) {
    test('confirmed Reset returns a reusable session: $suspended', () async {
      final channel = ScriptedChannel([
        (_) => [ok()],
        if (suspended)
          (_) => [
            pb.ChildEvent(
              functionCall: pb.FunctionCall(functionName: 'f', callId: 1),
            ),
          ],
        (_) => [ok()],
        (_) => [ok()],
        (_) => [ok()],
      ]);
      var spawns = 0;
      final pool = await WorkerPool.start(
        const PoolOptions(minProcesses: 0, maxProcesses: 1),
        () => PendingSpawn((_) async {
          spawns++;
          return channel;
        }),
      );
      addTearDown(pool.close);
      final session = await _checkout(pool);
      if (suspended) {
        expect(await session.feedStart('f()'), isA<FunctionSnapshot>());
      }
      Future<void>? firstEvidence;
      await _closeSessionWithEvidence(
        session,
        (value) => firstEvidence = value,
      );
      await firstEvidence;
      Future<void>? repeatedEvidence;
      await _closeSessionWithEvidence(
        session,
        (value) => repeatedEvidence = value,
      );
      expect(repeatedEvidence, same(firstEvidence));
      expect(channel.requests.where((r) => r.hasReset()), hasLength(1));
      expect(channel.kills, 0);
      final reused = await _checkout(pool);
      expect(spawns, 1);
      await _disposeAndRelease(reused);
      expect(channel.requests.where((r) => r.hasReset()), hasLength(2));
    });
  }

  for (final active in [false, true]) {
    test(
      'retirement waits for confirmation after active or failed Reset: $active',
      () async {
        final entered = Completer<void>();
        final inner = ScriptedChannel([
          (_) => [ok()],
          if (active)
            (request) {
              entered.complete();
              return hangAfter([])(request);
            }
          else
            (_) => [raised('ValueError', 'Reset failed')],
        ]);
        final channel = _RetiringChannel(inner);
        final pool = await WorkerPool.start(
          const PoolOptions(minProcesses: 0, maxProcesses: 1),
          () => PendingSpawn((_) async => channel),
        );
        addTearDown(pool.close);
        final session = await _checkout(pool);
        Future<void>? feed;
        if (active) {
          feed = expectLater(
            session.feedRun('active'),
            throwsA(isA<MontyCrashedError>()),
          );
          await entered.future;
        }
        final disposal = _disposeAndRelease(session);
        var confirmed = false;
        unawaited(disposal.then((_) => confirmed = true));
        await channel.closeEntered.future;
        await Future<void>.delayed(Duration.zero);
        expect(inner.kills, 1);
        expect(
          inner.requests.where((r) => r.hasReset()),
          hasLength(active ? 0 : 1),
        );
        expect(confirmed, isFalse);
        channel.released.complete();
        await disposal;
        await feed;
        expect(confirmed, isTrue);
        await session.close();
        expect(inner.kills, 1);
      },
    );
  }
}

Future<void> _disposeAndRelease(MontySession session) async {
  Future<void>? release;
  await _closeSessionWithEvidence(session, (evidence) => release = evidence);
  await release;
}

final _leases = Expando<WorkerLease>();

Future<MontySession> _checkout(WorkerPool pool) async {
  final lease = await pool.acquire();
  final session = await openPoolSession(
    lease,
    pool.options,
    const SessionConfig(),
  );
  _leases[session] = lease;
  return session;
}

Future<void> _closeSessionWithEvidence(
  MontySession session,
  void Function(Future<void>) observe,
) {
  _leases[session]!.observeDisposal(observe);
  return session.close();
}
