import 'dart:async';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';
import 'package:dart_monty/src/core/fake_monty_session.dart';
import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';
import 'package:test/test.dart';

import '../legacy/core/unit/telemetry/recording_adapter.dart';
import '../legacy/core/unit/worker/_pool_support.dart';
import '../legacy/core/unit/worker/_scripted_channel.dart';

final class _ThrowingAttributes implements Map<String, MontyValue> {
  final accessed = Completer<void>();

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (!accessed.isCompleted) accessed.complete();
    throw StateError('attributes');
  }
}

final class _HeldChannel
    with RecordedChannel
    implements ChannelReleaseEvidence {
  _HeldChannel(this.inner);

  final ScriptedChannel inner;
  final resetEntered = Completer<void>();
  final reset = Completer<pb.ChildEvent>();
  final released = Completer<void>();
  int closes = 0;
  StateError? evidenceError;

  @override
  bool get isAlive => inner.isAlive;

  @override
  Future<void> get resourceRelease {
    final error = evidenceError;
    if (error != null) throw error;
    return released.future;
  }

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) {
    inner.recorder = recorder;
    if (request.hasReset()) {
      recorder?.beginTurn(request);
      resetEntered.complete();
      return reset.future;
    }
    return inner.turn(request, onPrint: onPrint);
  }

  @override
  void kill() => inner.kill();

  @override
  Future<void> close({Duration? timeout}) async {
    closes++;
  }
}

Future<Monty> _pool(MontyChannel channel) => startMonty(
  const PoolOptions(minProcesses: 0, maxProcesses: 1),
  open: () => PendingSpawn((_) async => channel),
);

const _bound = Duration(milliseconds: 30);

final class _PausedTurn {
  final paused = Completer<PoolTimer>();

  Future<T> run<T>(Future<T> Function() body) => runZoned(
    body,
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, duration, callback) {
        if (duration != Duration.zero || paused.isCompleted) {
          return parent.createTimer(zone, duration, callback);
        }
        final timer = PoolTimer(duration, zone.bindCallback(callback));
        paused.complete(timer);
        return timer;
      },
    ),
  );
}

void main() {
  for (final configure in [false, true]) {
    test(
      'unavailable release evidence reports '
      '${configure ? 'Configure' : 'feed'} crash',
      () async {
        final channel = _HeldChannel(
          ScriptedChannel([
            if (!configure) (_) => [ok()],
            (_) => [fatal('crash before evidence failure')],
          ]),
        )..evidenceError = StateError('evidence getter');
        final pool = await _pool(channel);
        addTearDown(pool.close);
        final session = configure ? null : await pool.checkout();
        final work = session == null
            ? pool.checkout()
            : session.feedRun('fatal');
        await expectLater(
          work.timeout(const Duration(seconds: 1)),
          throwsA(isA<MontyCrashedError>()),
        );
        expect(pool.liveWorkers, 1);
        if (session != null) {
          final receipt = await session.closeBounded(_bound);
          expect(receipt.releasePending, isTrue);
          expect(receipt.releaseEvidenceUnavailable, isTrue);
          expect(receipt.deadlineExpired, isFalse);
        }
      },
    );
  }

  test(
    'closed unopened fake keeps successful receipt with an immediate timer',
    () async {
      final session = FakeMontySession();
      await session.close();
      final timers = <PoolTimer>[];
      await runZoned(
        () async {
          final closing = session.closeBounded(Duration.zero);
          for (final timer in timers) {
            timer.fire();
          }
          final receipt = await closing;
          expect(receipt.deadlineExpired, isFalse);
          expect(receipt.firstCause, isNull);
          expect(receipt.releasePending, isFalse);
          expect(await session.closeBounded(_bound), same(receipt));
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            final timer = PoolTimer(duration, zone.bindCallback(callback));
            timers.add(timer);
            return timer;
          },
        ),
      );
    },
  );

  test(
    'stuck Reset hands off, retains evidence and rejects a late return',
    () async {
      final inner = ScriptedChannel([
        (_) => [ok()],
      ]);
      final channel = _HeldChannel(inner);
      final pool = await _pool(channel);
      addTearDown(pool.close);
      final session = await pool.checkout();
      final safe = session.safeCleanup;
      final release = session.resourceRelease;
      var confirmed = false;
      unawaited(release.then((_) => confirmed = true));
      final ordinary = session.close();
      await channel.resetEntered.future;
      final receipt = await session.closeBounded(_bound);
      await ordinary;
      await safe;
      expect(receipt.deadlineExpired, isTrue);
      expect(receipt.releasePending, isTrue);
      expect(receipt.releaseEvidenceUnavailable, isFalse);
      expect(receipt.resourceRelease, same(release));
      expect(confirmed, isFalse);
      expect(inner.kills, 1);
      channel.reset.complete(ok());
      await Future<void>.delayed(Duration.zero);
      expect(confirmed, isFalse);
      expect(await session.closeBounded(Duration.zero), same(receipt));
      channel.released.complete();
      await release;
      expect(receipt.releasePending, isTrue);
      expect(inner.kills, 1);
    },
  );

  test('concurrent bounds shorten one Reset and cannot extend it', () async {
    final channel = _HeldChannel(
      ScriptedChannel([
        (_) => [ok()],
      ]),
    );
    final pool = await _pool(channel);
    addTearDown(pool.close);
    final session = await pool.checkout();
    final long = session.closeBounded(const Duration(seconds: 10));
    await channel.resetEntered.future;
    final short = session.closeBounded(_bound);
    final later = session.closeBounded(const Duration(seconds: 20));
    final result = await short.timeout(const Duration(seconds: 1));
    expect(await long, same(result));
    expect(await later, same(result));
    expect(channel.inner.kills, 1);
    channel.released.complete();
    channel.reset.complete(ok());
    await result.resourceRelease;
  });

  for (final suspended in [false, true]) {
    test(
      'Reset returns a reusable interpreter, suspended: $suspended',
      () async {
        final channel = ScriptedChannel([
          (_) => [ok()],
          if (suspended)
            (_) => [
              pb.ChildEvent(functionCall: pb.FunctionCall(functionName: 'f')),
            ],
          (_) => [ok()],
          (_) => [ok()],
          (_) => [ok()],
        ]);
        final pool = await _pool(channel);
        addTearDown(pool.close);
        final session = await pool.checkout();
        if (suspended) await session.feedStart('f()');
        final result = await session.closeBounded(const Duration(seconds: 1));
        expect(result.deadlineExpired, isFalse);
        expect(result.releasePending, isFalse);
        expect(result.firstCause, isNull);
        await session.safeCleanup;
        await result.resourceRelease;
        final next = await pool.checkout();
        expect(channel.kills, 0);
        await next.close();
        expect(channel.requests.where((r) => r.hasReset()), hasLength(2));
      },
    );
  }

  test(
    'Reset timeout remains in the receipt after nonthrowing close',
    () async {
      final timers = PoolTimers();
      await timers.run(() async {
        final channel = ScriptedChannel([configurePool, hangAfter([])]);
        final pool = await poolWith(
          [channel],
          options: const PoolOptions(
            minProcesses: 0,
            maxProcesses: 1,
            requestTimeout: Duration(seconds: 20),
          ),
        );
        addTearDown(pool.close);
        final session = await pool.checkout();
        final closing = session.close();
        await pumpEventQueue();
        timers.fire();
        await closing;
        final receipt = await session.closeBounded(_bound);
        expect(receipt.firstCause, isA<TimeoutException>());
        expect(receipt.deadlineExpired, isFalse);
        expect(receipt.releasePending, isFalse);
        await receipt.resourceRelease;
      });
    },
  );

  test('failed Reset preserves its first cause through the deadline', () async {
    final channel = _HeldChannel(
      ScriptedChannel([
        (_) => [ok()],
      ]),
    );
    final pool = await _pool(channel);
    addTearDown(pool.close);
    final session = await pool.checkout();
    final closing = session.closeBounded(_bound);
    await channel.resetEntered.future;
    final error = StateError('first Reset failure');
    channel.reset.completeError(error, StackTrace.current);
    await session.safeCleanup;
    final receipt = await closing;
    expect(receipt.firstCause, same(error));
    expect(receipt.deadlineExpired, isTrue);
    expect(channel.inner.kills, 1);
    channel.released.complete();
    await receipt.resourceRelease;
  });

  test(
    'active close fails a blocked print promptly before destruction',
    () async {
      final entered = Completer<void>();
      final answer = Completer<void>();
      final inner = ScriptedChannel([
        (_) => [ok()],
        (_) => [
          printed([(pb.PrintStream.PRINT_STREAM_STDOUT, 'hello')]),
          ok(),
        ],
      ]);
      final channel = _HeldChannel(inner);
      final pool = await _pool(channel);
      addTearDown(pool.close);
      final session = await pool.checkout();
      final feed = expectLater(
        session.feedRun(
          'print(1)',
          printCallback: (_, _) {
            entered.complete();
            return answer.future;
          },
        ),
        throwsA(isA<MontyCrashedError>()),
      );
      await entered.future;
      final closing = session.closeBounded(_bound);
      await session.safeCleanup;
      await feed;
      expect(channel.resetEntered.isCompleted, isFalse);
      expect(inner.kills, 1);
      final receipt = await closing;
      expect(receipt.firstCause, isA<MontyCrashedError>());
      expect(receipt.releasePending, isTrue);
      answer.completeError(
        StateError('late print failure'),
        StackTrace.current,
      );
      channel.released.complete();
      await receipt.resourceRelease;
    },
  );

  test(
    'failed release evidence stays pending and is reported unavailable',
    () async {
      final channel = _HeldChannel(
        ScriptedChannel([
          (_) => [ok()],
        ]),
      );
      final pool = await _pool(channel);
      addTearDown(pool.close);
      final session = await pool.checkout();
      final closing = session.closeBounded(const Duration(seconds: 10));
      await channel.resetEntered.future;
      channel.reset.completeError(StateError('Reset'), StackTrace.current);
      await session.safeCleanup;
      channel.released.completeError(
        StateError('evidence'),
        StackTrace.current,
      );
      final receipt = await closing.timeout(const Duration(seconds: 1));
      expect(receipt.deadlineExpired, isFalse);
      expect(receipt.releaseEvidenceUnavailable, isTrue);
      expect(receipt.releasePending, isTrue);
      var released = false;
      unawaited(receipt.resourceRelease.then((_) => released = true));
      await Future<void>.delayed(Duration.zero);
      expect(released, isFalse);
    },
  );

  test('failed release evidence before close settles without expiry', () async {
    final channel = _HeldChannel(
      ScriptedChannel([
        (_) => [ok()],
        (_) => [fatal('feed failure')],
      ]),
    )..evidenceError = StateError('evidence getter');
    final pool = await _pool(channel);
    addTearDown(pool.close);
    final session = await pool.checkout();
    final feed = expectLater(
      session.feedRun('fatal'),
      throwsA(isA<MontyCrashedError>()),
    );
    await pumpEventQueue();
    final receipt = await session
        .closeBounded(const Duration(seconds: 10))
        .timeout(const Duration(seconds: 1));
    await feed;
    expect(receipt.deadlineExpired, isFalse);
    expect(receipt.releaseEvidenceUnavailable, isTrue);
    expect(receipt.releasePending, isTrue);
    var released = false;
    unawaited(receipt.resourceRelease.then((_) => released = true));
    await pumpEventQueue();
    expect(released, isFalse);
  });

  test('a fatal feed cause precedes later close and deadline facts', () async {
    final channel = _HeldChannel(
      ScriptedChannel([
        (_) => [ok()],
        (_) => [fatal('first fatal failure')],
      ]),
    );
    final pool = await _pool(channel);
    addTearDown(pool.close);
    final session = await pool.checkout();
    Object? cause;
    final feed = expectLater(
      session.feedRun('fatal').onError<MontyCrashedError>((error, stack) {
        cause = error;
        Error.throwWithStackTrace(error, stack);
      }),
      throwsA(isA<MontyCrashedError>()),
    );
    await pumpEventQueue();
    expect(cause, isNull);
    expect(pool.liveWorkers, 1);
    final receipt = await session.closeBounded(_bound);
    await feed;
    expect(pool.liveWorkers, 1);
    expect(cause, isA<MontyCrashedError>());
    expect(receipt.firstCause, same(cause));
    expect(receipt.deadlineExpired, isTrue);
    expect(channel.resetEntered.isCompleted, isFalse);
    expect(channel.inner.kills, 1);
    channel.released.complete();
    await receipt.resourceRelease;
  });

  test('discarded malformed snapshot records a close cause', () async {
    final channel = ScriptedChannel([
      (_) => [ok()],
      (_) => [
        pb.ChildEvent(
          functionCall: pb.FunctionCall(functionName: 'f', args: [99]),
        ),
      ],
    ]);
    final pool = await _pool(channel);
    addTearDown(pool.close);
    final session = await pool.checkout();
    await expectLater(
      session.feedStart('f()'),
      throwsA(isA<MontyCrashedError>()),
    );
    final receipt = await session.closeBounded(_bound);
    expect(receipt.firstCause, isNotNull);
  });

  for (final snapshot in [false, true]) {
    test('late host failure leaves Reset alive, snapshot: $snapshot', () async {
      final entered = Completer<void>();
      final answer = Completer<MontyValue>();
      final channel = _HeldChannel(
        ScriptedChannel([
          (_) => [ok()],
          (_) => [
            pb.ChildEvent(functionCall: pb.FunctionCall(functionName: 'f')),
          ],
        ]),
      );
      final pool = await _pool(channel);
      addTearDown(pool.close);
      final session = await pool.checkout();
      final externalLookup = {
        'f': ExternalFunction('f', (_, _) {
          entered.complete();
          return answer.future;
        }),
      };
      final Future<Object?> work;
      if (snapshot) {
        final suspended =
            await session.feedStart(
                  'f()',
                  externalLookup: externalLookup,
                )
                as FunctionSnapshot;
        work = suspended.resumeAuto();
      } else {
        work = session.feedRun('f()', externalLookup: externalLookup);
      }
      final feeding = expectLater(work, throwsA(isA<StateError>()));
      await entered.future;
      final closing = session.closeBounded(const Duration(seconds: 1));
      await channel.resetEntered.future;
      await feeding;
      final attributes = _ThrowingAttributes();
      answer.completeError(
        ExternalException(
          PythonException.jsonJsonDecodeError,
          'late',
          attributes: attributes,
        ),
      );
      await attributes.accessed.future;
      await pumpEventQueue();
      expect(channel.inner.kills, 0);
      channel.reset.complete(ok());
      final receipt = await closing;
      expect(receipt.deadlineExpired, isFalse);
      expect(receipt.firstCause, isNull);
    });
  }

  test('fake bounded close covers an opening session', () async {
    final session = FakeMontySession()..willReturn(const MontyInt(1));
    final feeding = expectLater(session.feedRun('1'), throwsA(anything));
    final receipt = await session.closeBounded(Duration.zero);
    await session.safeCleanup;
    await receipt.resourceRelease.timeout(const Duration(seconds: 1));
    await feeding;
    await session.close();
    expect(receipt.deadlineExpired, isTrue);
  });

  for (final scenario in [
    'protocol reply',
    'function snapshot',
    'OS snapshot',
    'idle load',
    'suspended load',
  ]) {
    test('$scenario discard records a first close cause', () async {
      final event = switch (scenario) {
        'function snapshot' => pb.ChildEvent(
          functionCall: pb.FunctionCall(functionName: 'f', args: [99]),
        ),
        'OS snapshot' => pb.ChildEvent(osCall: pb.OsCall()),
        'suspended load' => pb.ChildEvent(
          functionCall: pb.FunctionCall(functionName: 'f'),
        ),
        _ => ok(),
      };
      final channel = ScriptedChannel([
        (_) => [ok()],
        (_) => [event],
      ]);
      final pool = await _pool(channel);
      addTearDown(pool.close);
      final session = await pool.checkout();
      final bytes = Uint8List.fromList([1]);
      final work = switch (scenario) {
        'protocol reply' => session.feedRun('1'),
        'idle load' => session.loadSnapshot(bytes),
        'suspended load' => session.loadSession(bytes),
        _ => session.feedStart('f()'),
      };
      await expectLater(work, throwsA(anything));
      final receipt = await session.closeBounded(const Duration(seconds: 1));
      expect(receipt.firstCause, isA<MontyCrashedError>());
      expect(receipt.deadlineExpired, isFalse);
      expect(receipt.releasePending, isFalse);
      expect(channel.kills, 1);
      expect(channel.requests.any((request) => request.hasReset()), isFalse);
    });
  }

  for (final fatalFeed in [false, true]) {
    test(
      'closed pool retires without a new cause, fatal feed: $fatalFeed',
      () async {
        final channel = _HeldChannel(
          ScriptedChannel([
            (_) => [ok()],
            if (fatalFeed) (_) => [fatal('original failure')],
          ]),
        );
        final pool = await _pool(channel);
        addTearDown(pool.close);
        final session = await pool.checkout();
        Object? cause;
        Future<void>? feed;
        if (fatalFeed) {
          feed = expectLater(
            session.feedRun('fatal').onError<MontyCrashedError>((error, stack) {
              cause = error;
              Error.throwWithStackTrace(error, stack);
            }),
            throwsA(isA<MontyCrashedError>()),
          );
          await pumpEventQueue();
          expect(cause, isNull);
        }
        await pool.close();
        final closing = session.closeBounded(const Duration(seconds: 10));
        await session.safeCleanup;
        await feed;
        if (fatalFeed) expect(cause, isA<MontyCrashedError>());
        var settled = false;
        unawaited(closing.then((_) => settled = true));
        await pumpEventQueue();
        expect(settled, isFalse);
        expect(channel.resetEntered.isCompleted, isFalse);
        expect(channel.inner.kills, 1);
        channel.released.complete();
        final receipt = await closing;
        expect(receipt.firstCause, same(cause));
        expect(receipt.deadlineExpired, isFalse);
        expect(receipt.releasePending, isFalse);
        await receipt.resourceRelease;
      },
    );
  }

  test('fake close joins shorter bounds during opening', () async {
    final session = FakeMontySession()..willReturn(const MontyInt(1));
    final gate = _PausedTurn();
    final feed = gate.run(
      () => expectLater(session.feedRun('1'), throwsA(anything)),
    );
    final paused = await gate.paused.future;
    final first = session.closeBounded(const Duration(seconds: 10));
    final shorter = session.closeBounded(Duration.zero);
    final longer = session.closeBounded(const Duration(seconds: 20));
    final receipt = await shorter;
    expect(await first.timeout(const Duration(seconds: 1)), same(receipt));
    expect(await longer, same(receipt));
    expect(receipt.firstCause, isA<MontyCrashedError>());
    paused.fire();
    await feed;
    await session.close();
    expect(await session.closeBounded(_bound), same(receipt));
    expect(receipt.deadlineExpired, isTrue);
  });

  test('fake close absorbs an opening failure after expiry', () async {
    final session = FakeMontySession()..willReturn(const MontyInt(1));
    final paused = Completer<void Function()>();
    var held = false;
    final feed = runZoned(
      () =>
          expectLater(session.feedRun('1'), throwsA(isA<MontyCrashedError>())),
      zoneSpecification: ZoneSpecification(
        scheduleMicrotask: (self, parent, zone, callback) {
          if (!held) {
            held = true;
            paused.complete(() => parent.scheduleMicrotask(zone, callback));
          } else {
            parent.scheduleMicrotask(zone, callback);
          }
        },
      ),
    );
    final resume = await paused.future;
    final receipt = await session.closeBounded(Duration.zero);
    resume();
    await feed;
    await session.close();
    await session.close();
    await session.resourceRelease;
    expect(receipt.firstCause, isA<MontyCrashedError>());
    expect(await session.closeBounded(_bound), same(receipt));
  });

  for (final opening in [false, true]) {
    test('fake bounds a stalled ${opening ? 'opening' : 'Reset'}', () async {
      final session = FakeMontySession()..willReturn(const MontyInt(1));
      final gate = _PausedTurn();
      final Future<void> pending;
      if (opening) {
        pending = gate.run(
          () => expectLater(session.feedRun('1'), throwsA(anything)),
        );
      } else {
        expect(await session.feedRun('1'), const MontyInt(1));
        pending = gate.run(session.close);
      }
      final paused = await gate.paused.future;
      final receipt = await session
          .closeBounded(_bound)
          .timeout(const Duration(seconds: 1));
      await session.safeCleanup;
      expect(receipt.deadlineExpired, isTrue);
      expect(receipt.firstCause, isA<MontyCrashedError>());
      expect(receipt.resourceRelease, same(session.resourceRelease));
      expect(session.isClosed, isTrue);
      expect(paused.isActive, isTrue);
      await expectLater(session.feedRun('later'), throwsStateError);
      paused.fire();
      await pending;
      await session.close();
      await receipt.resourceRelease.timeout(const Duration(seconds: 1));
      await session.resourceRelease;
      await pumpEventQueue();
    });
  }

  for (final opened in [false, true]) {
    test('fake close signals settle once, opened: $opened', () async {
      final session = FakeMontySession();
      if (opened) {
        session.willReturn(const MontyInt(1));
        await session.feedRun('1');
      }
      final safe = session.safeCleanup;
      final release = session.resourceRelease;
      final ordinary = session.close();
      final receipts = await Future.wait([
        session.closeBounded(_bound),
        session.closeBounded(const Duration(seconds: 1)),
      ]);
      await ordinary;
      await safe;
      await release;
      expect(session.safeCleanup, same(safe));
      expect(session.resourceRelease, same(release));
      expect(receipts.last, same(receipts.first));
      expect(await session.closeBounded(_bound), same(receipts.first));
      for (final receipt in receipts) {
        expect(receipt.resourceRelease, same(release));
        expect(receipt.firstCause, isNull);
        expect(receipt.deadlineExpired, isFalse);
        expect(receipt.releasePending, isFalse);
        await receipt.resourceRelease;
      }
      await session.close();
      await pumpEventQueue();
    });
  }

  test('safe cleanup drains one recorder and seals late telemetry', () async {
    final recorded = RecordingAdapter();
    instrumentTelemetry(recorded);
    final channels = [
      _HeldChannel(
        ScriptedChannel([
          (_) => [ok()],
        ]),
      ),
      _HeldChannel(
        ScriptedChannel([
          (_) => [ok()],
        ]),
      ),
    ];
    var index = 0;
    final pool = await startMonty(
      const PoolOptions(minProcesses: 0, maxProcesses: 2),
      open: () => PendingSpawn((_) async => channels[index++]),
    );
    addTearDown(pool.close);
    final first = await pool.checkout();
    final second = await pool.checkout();
    final siblingToken = recorded.spans.last;
    await first.closeBounded(Duration.zero);
    await first.safeCleanup;
    expect(recorded.endedSpans, isNot(contains(siblingToken)));
    final count = recorded.spans.length;
    channels.first.recorder?.beginTurn(
      pb.ParentRequest(configure: pb.Configure()),
    );
    expect(recorded.spans, hasLength(count));
    channels.first.reset.complete(ok());
    channels.first.released.complete();
    final closing = second.closeBounded(Duration.zero);
    await closing;
    expect(recorded.endedSpans, contains(siblingToken));
    channels.last.reset.complete(ok());
    channels.last.released.complete();
  });
}
