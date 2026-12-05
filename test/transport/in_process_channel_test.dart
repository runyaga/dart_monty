@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/frame.dart';
import 'package:dart_monty/src/protocol/monty_error.dart'
    show MontyCrashedErrorInternal;
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/wire_scalars.dart';
import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/in_process_channel.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';
import 'package:test/test.dart';
import '../legacy/core/unit/telemetry/recording_adapter.dart';

final class _Bindings implements InProcessBindings {
  SendPort? port;
  Uint8List? request;
  int status = 0;
  int closes = 0;
  @override
  int get protocolVersion => 7;
  @override
  int open(int nativePort) {
    expect(nativePort, port!.nativePort);
    return 7;
  }

  @override
  int dispatch(int handle, Uint8List frame) {
    expect(handle, 7);
    request = Uint8List.fromList(frame);
    frame.fillRange(0, frame.length, 255);
    return status;
  }

  @override
  int cancel(int handle) {
    port?.send(3);
    return 0;
  }

  @override
  int close(int handle) {
    closes++;
    port?.send(3);
    return 0;
  }

  void send(Object message) => port!.send(message);
  void reply(List<pb.ChildEvent> events, int outcome) {
    send(
      Uint8List.fromList([for (final event in events) ...Frame.encode(event)]),
    );
    send(outcome);
  }
}

pb.ParentRequest _request() => pb.ParentRequest(shutdown: pb.Shutdown());
pb.ChildEvent _printed(String text) => pb.ChildEvent(
  print: pb.Print(segments: [pb.PrintSegment(text: text)]),
);
pb.ChildEvent _ok() => pb.ChildEvent(ok: pb.Ok());
pb.ChildEvent _fatal(String message) =>
    pb.ChildEvent(fatalError: pb.FatalError(message: message));

(_Bindings, InProcessChannel) _channel({bool typedFailures = false}) {
  final bindings = _Bindings();
  final port = ReceivePort();
  bindings.port = port.sendPort;
  final channel = InProcessChannel.withPort(
    bindings,
    port,
    typedFailures: typedFailures,
  );
  addTearDown(() async {
    final closing = channel.close();
    bindings.send(3);
    await closing;
  });
  return (bindings, channel);
}

void main() {
  for (final typed in [false, true]) {
    for (final (outcome, cause) in [
      (10, CrashCause.outOfMemory),
      (11, CrashCause.killed),
      (12, CrashCause.vanished),
    ]) {
      test('typed outcome $outcome requires wasm opt-in $typed', () async {
        final (bindings, channel) = _channel(typedFailures: typed);
        final pending = channel.turn(_request());
        final assertion = expectLater(
          pending,
          throwsA(
            isA<MontyCrashedError>()
                .having(
                  (error) => error.cause,
                  'cause',
                  typed ? cause : CrashCause.protocol,
                )
                .having((error) => error.exitStatus, 'exit status', isNull),
          ),
        );
        bindings.reply([
          pb.ChildEvent(fatalError: pb.FatalError(message: 'detail')),
        ], outcome);
        await assertion;
      });
    }
  }

  test('decodes multiple frames and awaits prints in order', () async {
    final (bindings, channel) = _channel();
    final release = Completer<void>();
    final prints = <String>[];
    final entered = Completer<void>();
    var completed = false;
    final pending = channel.turn(
      _request(),
      onPrint: (event) async {
        prints.add(event.segments.single.text);
        if (prints.length == 1) {
          entered.complete();
          await release.future;
        }
      },
    );
    unawaited(pending.then((_) => completed = true));
    bindings.reply([_printed('one'), _printed('two'), _ok()], 0);
    await entered.future;
    expect(prints, ['one']);
    expect(completed, false);
    release.complete();
    expect((await pending).hasOk(), true);
    expect(prints, ['one', 'two']);
    expect(channel.isAlive, true);
    final body = Frame.split(bindings.request!).single;
    expect(pb.ParentRequest.fromBuffer(body).hasShutdown(), true);
  });
  test('terminal frame waits for outcome before completing', () async {
    final (bindings, channel) = _channel();
    var complete = false;
    final pending = channel.turn(_request());
    unawaited(pending.then((_) => complete = true));
    bindings.send(Frame.encode(_ok()));
    await expectLater(channel.turn(_request()), throwsStateError);
    expect(complete, false);
    bindings.send(0);
    expect((await pending).hasOk(), true);
  });
  test(
    'print failure drains the turn and preserves the original error',
    () async {
      final (bindings, channel) = _channel();
      final error = StateError('print failed');
      final pending = channel.turn(_request(), onPrint: (_) => throw error);
      final assertion = expectLater(pending, throwsA(same(error)));
      bindings.reply([_printed('one'), _printed('two'), _ok()], 0);
      await assertion;
      expect(channel.isAlive, true);
      final next = channel.turn(_request());
      bindings.reply([_ok()], 0);
      expect((await next).hasOk(), true);
    },
  );
  test('refuses concurrent turns until print delivery finishes', () async {
    final (bindings, channel) = _channel();
    final release = Completer<void>();
    final entered = Completer<void>();
    final pending = channel.turn(
      _request(),
      onPrint: (_) async {
        entered.complete();
        await release.future;
      },
    );
    bindings.reply([_printed('one'), _ok()], 0);
    await entered.future;
    await expectLater(channel.turn(_request()), throwsStateError);
    release.complete();
    await pending;
  });
  test('shutdown outcome permits terminal reply before exit', () async {
    final (bindings, channel) = _channel();
    final pending = channel.turn(_request());
    bindings
      ..reply([_ok()], 1)
      ..send(3);
    expect((await pending).hasOk(), true);
    expect(channel.isAlive, false);
    await expectLater(channel.turn(_request()), throwsStateError);
  });
  test('rejected dispatch makes later turns unusable', () async {
    final (bindings, channel) = _channel();
    bindings.status = -1;
    await expectLater(
      channel.turn(_request()),
      throwsA(isA<MontyCrashedError>()),
    );
    expect(channel.isAlive, false);
    await expectLater(
      channel.turn(_request()),
      throwsA(isA<MontyCrashedError>()),
    );
    expect(bindings.closes, 0);
  });
  test('delivers prints before reporting a fatal native error', () async {
    final (bindings, channel) = _channel();
    final prints = <String>[];
    final pending = channel.turn(
      _request(),
      onPrint: (event) {
        prints.add(event.segments.single.text);
      },
    );
    final assertion = expectLater(
      pending,
      throwsA(
        isA<MontyCrashedError>().having(
          (error) => error.toString(),
          'message',
          contains('fatal native'),
        ),
      ),
    );
    bindings.reply([
      _printed('before fatal'),
      pb.ChildEvent(fatalError: pb.FatalError(message: 'fatal native')),
    ], 2);
    await assertion;
    expect(prints, ['before fatal']);
    expect(channel.isAlive, false);
  });
  test('a startup fatal frame crashes the channel before any turn', () async {
    final (bindings, channel) = _channel(typedFailures: true);
    bindings
      ..send(Frame.encode(_fatal('the wasm host failed to start')))
      ..send(11)
      ..send(3);
    await pumpEventQueue();
    await expectLater(
      channel.turn(_request()),
      throwsA(
        isA<MontyCrashedError>()
            .having((error) => error.cause, 'cause', CrashCause.killed)
            .having(
              (error) => error.detail,
              'detail',
              'the wasm host failed to start',
            ),
      ),
    );
    expect(channel.isAlive, false);
  });

  test('an unsolicited frame without typed failures is protocol', () async {
    final (bindings, channel) = _channel();
    bindings
      ..send(Frame.encode(_fatal('the wasm host failed to start')))
      ..send(11)
      ..send(3);
    await pumpEventQueue();
    await expectLater(
      channel.turn(_request()),
      throwsA(
        isA<MontyCrashedError>()
            .having((error) => error.cause, 'cause', CrashCause.protocol)
            .having((error) => error.exitStatus, 'exit status', isNull),
      ),
    );
    expect(channel.isAlive, false);
  });

  _recordingTests();
  _badReplies();
}

void _badReplies() {
  final cases = <String, List<Object>>{
    'truncated frame': [
      Uint8List.fromList([1, 0]),
      0,
    ],
    'invalid protobuf': [
      Uint8List.fromList([1, 0, 0, 0, 255]),
      0,
    ],
    'empty events': [Uint8List(0), 0],
    'missing terminal': [Frame.encode(_printed('one')), 0],
    'duplicate terminal': [
      Uint8List.fromList([...Frame.encode(_ok()), ...Frame.encode(_ok())]),
      0,
    ],
    'prints after terminal': [
      Uint8List.fromList([
        ...Frame.encode(_ok()),
        ...Frame.encode(_printed('late')),
      ]),
      0,
    ],
    'fatal outcome': [Frame.encode(_ok()), 2],
    'fatal event': [
      Frame.encode(
        pb.ChildEvent(fatalError: pb.FatalError(message: 'fatal native')),
      ),
      2,
    ],
    'unknown outcome': [Frame.encode(_ok()), 9],
    'exit without outcome': [Frame.encode(_ok()), 3],
  };
  for (final entry in cases.entries) {
    test('${entry.key} fails the active turn and later turns', () async {
      final (bindings, channel) = _channel();
      final pending = channel.turn(_request());
      final assertion = expectLater(pending, throwsA(isA<MontyCrashedError>()));
      entry.value.forEach(bindings.send);
      await assertion;
      expect(channel.isAlive, false);
      await expectLater(
        channel.turn(_request()),
        throwsA(isA<MontyCrashedError>()),
      );
    });
  }
}

void _recordingTests() {
  final adapter = RecordingAdapter();
  instrumentTelemetry(adapter);
  for (final kill in [false, true]) {
    test('records decoded prints and closes spans on kill=$kill', () async {
      adapter.endedSpans.clear();
      adapter.logs.clear();
      adapter.spans.clear();
      await Future.sync(() async {
        final (bindings, channel) = _channel();
        channel.recorder = TelemetryRecorder(telemetryBridge!, null);
        expect(channel.telemetryPid, isNull);
        final configured = channel.turn(
          pb.ParentRequest(configure: pb.Configure(montyVersion: '1.1.0')),
        );
        bindings.reply([_ok()], 0);
        await configured;
        final pending = channel.turn(
          pb.ParentRequest(feed: pb.Feed(code: 'print("hello")')),
        );
        bindings.reply([
          _printed('hello'),
          pb.ChildEvent(
            complete: pb.Complete(
              value: 0,
              values: pb.Arena(nodes: [intNode(1)]),
            ),
          ),
        ], 0);
        await pending;
        expect(adapter.logs.single.attributes['text'], 'hello');
        expect(adapter.spans.map((span) => span.name), contains('run code'));
        expect(adapter.measurements, isNotEmpty);
        if (kill) {
          final active = channel.turn(
            pb.ParentRequest(feed: pb.Feed(code: 'pending()')),
          );
          final failed = expectLater(active, throwsA(isA<MontyCrashedError>()));
          channel.kill();
          await failed;
        } else {
          await channel.close();
        }
        await channel.resourceRelease;
        expect(adapter.endedSpans.length, adapter.spans.length);
        expect(
          adapter.spans.every(
            (span) => !span.attributes.containsKey('worker_pid'),
          ),
          isTrue,
        );
      });
    });
  }

  test('withPort rejects protocols outside 7 to 8', () {
    for (final unsupported in [0, 5, 6, 9]) {
      final port = ReceivePort();
      expect(
        () => InProcessChannel.withPort(_VersionedBindings(unsupported), port),
        throwsA(
          isA<MontyCrashedError>().having(
            (e) => e.cause,
            'cause',
            CrashCause.fatal,
          ),
        ),
      );
    }
  });
}

final class _VersionedBindings extends _Bindings {
  _VersionedBindings(this._version);

  final int _version;

  @override
  int get protocolVersion => _version;
}
