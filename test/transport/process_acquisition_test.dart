@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/process_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:test/test.dart';

import '../legacy/core/unit/worker/_channel_clock.dart';

void main() {
  test('cancelled spawn owns a late process until observed exit', () {
    final clock = ChannelClock();
    final uncaught = <Object>[];
    runZonedGuarded(() {
      clock.run(() {
        final pending = Completer<MontyChannel>();
        final process = _Process();
        final handle = PendingSpawn(
          (_) => pending.future,
        );
        var released = 0;
        unawaited(handle.resourceRelease.then((_) => released++));
        handle
          ..cancel()
          ..cancel();
        pending.complete(processChannelForTesting(process));
        clock.flush();
        expect(process.kills, 1);
        expect(released, 0);
        process.exited.complete(-9);
        clock.flush();
        expect(released, 1);
        handle.cancel();
        clock.elapse(const Duration(seconds: 2));
        expect(process.kills, 1);
        expect(released, 1);
        process.dispose();
        clock.flush();
      });
    }, (error, _) => uncaught.add(error));
    expect(uncaught, isEmpty);
  });

  test(
    'rejected late startup discharges ownership without an uncaught error',
    () {
      final clock = ChannelClock();
      final uncaught = <Object>[];
      runZonedGuarded(() {
        clock.run(() {
          final pending = Completer<MontyChannel>();
          final handle = PendingSpawn(
            (_) => pending.future,
          );
          var released = false;
          unawaited(handle.resourceRelease.then((_) => released = true));
          handle.cancel();
          pending.completeError(const ProcessException('injected', []));
          clock.flush();
          expect(released, isTrue);
        });
      }, (error, _) => uncaught.add(error));
      expect(uncaught, isEmpty);
    },
  );

  test('startup timeout retains capacity until late acquisition exits', () {
    final clock = ChannelClock();
    clock.run(() {
      final pending = Completer<MontyChannel>();
      final process = _Process();
      WorkerPool? pool;
      unawaited(
        WorkerPool.start(
          const PoolOptions(minProcesses: 0, maxProcesses: 1),
          () => PendingSpawn(
            (_) => pending.future,
          ),
          const Duration(milliseconds: 10),
        ).then((value) => pool = value),
      );
      clock.flush();
      unawaited(expectLater(pool!.acquire(), throwsA(isA<Exception>())));
      clock.elapse(const Duration(milliseconds: 10));
      expect(pool!.liveWorkers, 1);
      pending.complete(processChannelForTesting(process));
      clock.flush();
      expect(process.kills, 1);
      expect(pool!.liveWorkers, 1);
      process.exited.complete(-9);
      clock.flush();
      expect(pool!.liveWorkers, 0);
      unawaited(pool!.close());
      process.dispose();
      clock.elapse(const Duration(seconds: 2));
    });
  });
}

final class _Process implements Process {
  final output = StreamController<List<int>>();
  final errors = StreamController<List<int>>();
  final input = StreamController<List<int>>()..stream.listen((_) {});
  final exited = Completer<int>();
  int kills = 0;

  @override
  late final IOSink stdin = IOSink(input.sink);

  @override
  Stream<List<int>> get stdout => output.stream;

  @override
  Stream<List<int>> get stderr => errors.stream;

  @override
  Future<int> get exitCode => exited.future;

  @override
  int get pid => 4242;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    kills++;
    return true;
  }

  void dispose() {
    unawaited(output.close());
    unawaited(errors.close());
    unawaited(stdin.close());
  }
}
