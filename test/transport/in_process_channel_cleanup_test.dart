@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/frame.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/in_process_channel.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:test/test.dart';

final class _Receiver extends Stream<dynamic> implements ReceivePort {
  final _port = ReceivePort();
  bool disposed = false;
  bool installed = false;

  @override
  SendPort get sendPort => _port.sendPort;

  @override
  void close() {
    disposed = true;
    _port.close();
  }

  @override
  StreamSubscription<dynamic> listen(
    void Function(dynamic)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    installed = true;
    return _port.listen(
      onData,
      onError: onError,
      onDone: onDone,
      cancelOnError: cancelOnError,
    );
  }
}

final class _Bindings implements InProcessBindings {
  _Bindings(this.receiver);
  final _Receiver receiver;
  final stops = <String>[];
  int dispatches = 0;
  int openResult = 7;
  int dispatchResult = 0;

  @override
  int get protocolVersion => 7;

  @override
  int open(int nativePort) {
    expect(receiver.installed, isTrue);
    expect(nativePort, receiver.sendPort.nativePort);
    return openResult;
  }

  @override
  int dispatch(int handle, Uint8List frame) {
    expect(handle, 7);
    dispatches++;
    return dispatchResult;
  }

  @override
  int cancel(int handle) {
    stops.add('cancel');
    return 0;
  }

  @override
  int close(int handle) {
    stops.add('close');
    return 0;
  }

  void send(Object message) => receiver.sendPort.send(message);
}

pb.ParentRequest _request() => pb.ParentRequest(reset: pb.Reset());

(_Bindings, InProcessChannel) _channel() {
  final receiver = _Receiver();
  final bindings = _Bindings(receiver);
  final channel = InProcessChannel.withPort(bindings, receiver);
  addTearDown(() async {
    final closing = channel.close();
    bindings.send(3);
    await closing;
  });
  return (bindings, channel);
}

final class _ObservedChannel implements ChannelReleaseEvidence {
  _ObservedChannel(this.inner);
  final InProcessChannel inner;
  int kills = 0;

  @override
  bool get isAlive => inner.isAlive;
  @override
  Future<void> get resourceRelease => inner.resourceRelease;
  @override
  Future<void> close({Duration? timeout}) => inner.close(timeout: timeout);
  @override
  void kill() {
    kills++;
    inner.kill();
  }

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) => inner.turn(request, onPrint: onPrint);
}

void main() {
  test('repro #520.2 close waits for native release', () async {
    final (bindings, channel) = _channel();
    var returned = false;
    var released = false;
    unawaited(channel.resourceRelease.then((_) => released = true));
    unawaited(
      channel
          .close(timeout: const Duration(seconds: 1))
          .then((_) => returned = true),
    );
    await Future<void>.delayed(const Duration(milliseconds: 60));
    stdout.writeln(
      'repro_520 direct returned=$returned released=$released '
      'stops=${bindings.stops}',
    );
    expect(returned, isFalse, reason: 'Close must await native release.');
  });

  test(
    'close timeout retains release evidence for later destruction',
    () async {
      final (bindings, channel) = _channel();
      final release = channel.resourceRelease;
      await expectLater(
        channel.close(timeout: const Duration(milliseconds: 10)),
        throwsA(isA<TimeoutException>()),
      );
      expect(channel.resourceRelease, same(release));
      expect(bindings.receiver.disposed, isFalse);
      expect(bindings.stops, ['close']);
      channel.kill();
      expect(bindings.stops, ['close', 'cancel']);
      bindings.send(3);
      await release;
      expect(bindings.receiver.disposed, isTrue);
    },
  );

  test('repro #520.2 pool close reaches cancel when release stalls', () async {
    final (bindings, channel) = _channel();
    final observed = _ObservedChannel(channel);
    final pool = await WorkerPool.start(
      const PoolOptions(maxProcesses: 1),
      () => PendingSpawn((_) async => observed),
    );
    var released = false;
    unawaited(channel.resourceRelease.then((_) => released = true));
    final clock = Stopwatch()..start();
    await pool.close();
    stdout
      ..writeln(
        'repro_520 pool returned=true released=$released '
        'stops=${bindings.stops} live=${pool.liveWorkers} '
        'kills=${observed.kills}',
      )
      ..writeln('repro_520 pool elapsedMs=${clock.elapsedMilliseconds}');
    expect(observed.kills, greaterThan(0));
    expect(bindings.stops, contains('cancel'));
  });

  test('repro #520.2 kill escalates graceful close', () async {
    final (bindings, channel) = _channel();
    final closing = channel.close();
    channel
      ..kill()
      ..kill();
    bindings.send(3);
    await closing;
    stdout.writeln('repro_520 explicit_kill stops=${bindings.stops}');
    expect(bindings.stops, ['close', 'cancel']);
  });

  test('bounded session Reset retains capacity until FFI outcome 3', () async {
    final (bindings, channel) = _channel();
    final pool = await startMonty(
      const PoolOptions(minProcesses: 0, maxProcesses: 1),
      open: () => PendingSpawn((_) async => channel),
    );
    addTearDown(pool.close);
    final checkout = pool.checkout();
    await pumpEventQueue();
    bindings
      ..send(Frame.encode(pb.ChildEvent(ok: pb.Ok())))
      ..send(0);
    final session = await checkout;
    final receipt = await session.closeBounded(
      const Duration(milliseconds: 10),
    );
    await session.safeCleanup;
    expect(receipt.deadlineExpired, isTrue);
    expect(receipt.releasePending, isTrue);
    expect(bindings.dispatches, 2);
    expect(bindings.stops, ['cancel']);
    expect(bindings.receiver.disposed, isFalse);
    var released = false;
    unawaited(receipt.resourceRelease.then((_) => released = true));
    bindings.send(0);
    await pumpEventQueue();
    expect(released, isFalse);
    bindings.send(3);
    await receipt.resourceRelease;
    expect(bindings.receiver.disposed, isTrue);
    expect(bindings.stops, ['cancel']);
  });

  test(
    'active close cancels once and retains receiver until destruction',
    () async {
      final (bindings, channel) = _channel();
      final turn = channel.turn(_request());
      final assertion = expectLater(turn, throwsA(isA<MontyCrashedError>()));
      final first = channel.close();
      final second = channel.close();
      await assertion;
      expect(bindings.stops, ['cancel']);
      expect(bindings.receiver.disposed, isFalse);
      await expectLater(
        channel.turn(_request()),
        throwsA(isA<MontyCrashedError>()),
      );
      expect(bindings.dispatches, 1);
      bindings
        ..send(Uint8List.fromList([255]))
        ..send(3);
      await first;
      await second;
      await channel.resourceRelease;
      expect(bindings.receiver.disposed, isTrue);
      expect(bindings.stops, ['cancel']);
    },
  );

  test('lease keeps capacity after its caller ends the close wait', () async {
    final (bindings, channel) = _channel();
    final pool = await WorkerPool.start(
      const PoolOptions(minProcesses: 0, maxProcesses: 1),
      () => PendingSpawn((_) async => channel),
    );
    final lease = await pool.acquire();
    Future<void>? released;
    lease.observeDisposal((future) => released = future);
    expect(released, isNotNull);
    final turn = channel.turn(_request());
    final assertion = expectLater(turn, throwsA(isA<MontyCrashedError>()));
    lease.kill();
    await assertion;
    final closing = channel.close();
    expect(pool.liveWorkers, 1);
    expect(bindings.receiver.disposed, isFalse);
    expect(bindings.stops, ['cancel']);
    bindings.send(3);
    await closing;
    await released!;
    expect(pool.liveWorkers, 0);
    expect(bindings.receiver.disposed, isTrue);
    expect(bindings.stops, ['cancel']);
    await pool.close();
  });

  test('pool idle shutdown keeps capacity until destruction', () async {
    final (bindings, channel) = _channel();
    final pool = await WorkerPool.start(
      const PoolOptions(maxProcesses: 1),
      () => PendingSpawn((_) async => channel),
    );
    final closing = pool.close();
    expect(pool.liveWorkers, 1);
    expect(bindings.stops, ['close']);
    expect(bindings.receiver.disposed, isFalse);
    await closing;
    expect(pool.liveWorkers, 1);
    expect(bindings.receiver.disposed, isFalse);
    bindings.send(3);
    await channel.resourceRelease;
    expect(pool.liveWorkers, 0);
    expect(bindings.stops, ['close', 'cancel']);
  });

  test(
    'Monty close settles while destruction evidence stays pending',
    () async {
      final (bindings, channel) = _channel();
      final monty = await startMonty(
        const PoolOptions(maxProcesses: 1),
        open: () => PendingSpawn((_) async => channel),
      );
      var released = false;
      unawaited(channel.resourceRelease.then((_) => released = true));
      await monty.close();
      expect(released, isFalse);
      expect(bindings.receiver.disposed, isFalse);
      expect(bindings.stops, ['close', 'cancel']);
    },
  );

  test('checkout limit keeps retirement capacity until destruction', () async {
    final (bindings, channel) = _channel();
    final pool = await WorkerPool.start(
      const PoolOptions(
        // The single-channel fixture has no replacement worker.
        minProcesses: 0,
        maxProcesses: 1,
        maxCheckoutsPerWorker: 1,
      ),
      () => PendingSpawn((_) async => channel),
    );
    addTearDown(pool.close);
    final lease = await pool.acquire();
    Future<void>? released;
    lease.observeDisposal((future) => released = future);
    final returning = lease.release();
    bindings
      ..send(Frame.encode(pb.ChildEvent(ok: pb.Ok())))
      ..send(0);
    await returning;
    expect(pool.liveWorkers, 1);
    expect(bindings.stops, ['cancel']);
    bindings.send(3);
    await released!;
    expect(pool.liveWorkers, 0);
    expect(bindings.stops, ['cancel']);
  });

  test('idle close permits one cancel escalation before destruction', () async {
    final (bindings, channel) = _channel();
    final closing = channel.close();
    channel.kill();
    expect(bindings.stops, ['close', 'cancel']);
    expect(bindings.receiver.disposed, isFalse);
    bindings.send(3);
    await closing;
    expect(bindings.stops, ['close', 'cancel']);
  });

  for (final outcome in [1, 2, 3]) {
    test(
      'native outcome $outcome drains prints without another stop',
      () async {
        await runZonedGuarded(
          () async {
            final (bindings, channel) = _channel();
            final entered = Completer<void>();
            final resume = Completer<void>();
            final error = StateError('handler');
            final turn = channel.turn(
              _request(),
              onPrint: (_) async {
                entered.complete();
                await resume.future;
                throw error;
              },
            );
            final assertion = expectLater(turn, throwsA(same(error)));
            bindings
              ..send(
                Uint8List.fromList([
                  ...Frame.encode(pb.ChildEvent(print: pb.Print())),
                  ...Frame.encode(pb.ChildEvent(ok: pb.Ok())),
                ]),
              )
              ..send(outcome == 3 ? 1 : outcome);
            await entered.future;
            if (outcome == 3) {
              bindings.send(3);
              await channel.resourceRelease;
            }
            channel.kill();
            bindings
              ..send(Frame.encode(pb.ChildEvent(ok: pb.Ok())))
              ..send(3);
            await channel.resourceRelease;
            resume.complete();
            await assertion;
            await channel.close();
            expect(bindings.stops, isEmpty);
          },
          (error, stack) =>
              fail('Unhandled native cleanup error: $error\n$stack'),
        );
      },
    );
  }

  for (final malformed in [false, true]) {
    test('failure retires once with malformed=$malformed', () async {
      final (bindings, channel) = _channel();
      if (!malformed) bindings.dispatchResult = -1;
      final assertion = expectLater(
        channel.turn(_request()),
        throwsA(isA<MontyCrashedError>()),
      );
      if (malformed) bindings.send('malformed');
      await assertion;
      final closing = channel.close();
      channel.kill();
      expect(bindings.stops, ['cancel']);
      bindings
        ..send(3)
        ..send('late');
      await closing;
      expect(bindings.stops, ['cancel']);
    });
  }

  test('failed open disposes its installed receiver without a stop', () {
    final receiver = _Receiver();
    final bindings = _Bindings(receiver)..openResult = -1;
    expect(
      () => InProcessChannel.withPort(bindings, receiver),
      throwsA(isA<MontyCrashedError>()),
    );
    expect(receiver.disposed, isTrue);
    expect(bindings.stops, isEmpty);
  });
}
