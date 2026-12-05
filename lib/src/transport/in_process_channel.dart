import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/frame.dart';
import 'package:dart_monty/src/protocol/frame_scan.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_channel.dart';

/// Decodes framed native replies and serializes print delivery per turn.
final class InProcessChannel
    with RecordedChannel
    implements MontyChannel, ChannelReleaseEvidence {
  /// Installs the cleanup receiver before opening the native handle.
  factory InProcessChannel.withPort(
    InProcessBindings bindings,
    ReceivePort port, {
    bool typedFailures = false,
  }) {
    try {
      _checkProtocolVersion(bindings.protocolVersion);
      final channel = InProcessChannel._(bindings, port, typedFailures);
      port.listen(
        (message) =>
            channel._recordingZone.run(() => channel._receive(message)),
      );
      channel._handle = bindings.open(port.sendPort.nativePort);
      if (channel._handle <= 0) {
        throw spawnError('The native worker refused a handle.');
      }

      return channel;
    } on Object {
      port.close();
      rethrow;
    }
  }

  InProcessChannel._(this._bindings, this._port, this._typedFailures);

  final bool _typedFailures;

  final InProcessBindings _bindings;
  final ReceivePort _port;
  int _handle = 0;
  Zone _recordingZone = Zone.current;
  final _released = Completer<void>();
  _NativeTurn? _active;
  Uint8List? _orphanFrame;
  MontyCrashedError? _crash;
  bool _ending = false;
  bool _gracefulClose = false;

  @override
  bool get isAlive => !_ending && _crash == null;

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) async {
    final crash = _crash;
    if (crash != null) throw repeatCrash(crash);
    if (_ending) throw StateError('The native channel is closed.');
    if (_active != null) throw StateError('One native turn at a time.');
    final frame = Frame.encode(request);
    final recording = switch (recorder) {
      final observer? => SentRecording(observer, request),
      null => null,
    };
    final active = _active = _NativeTurn(onPrint, recording);
    try {
      _dispatch(this, frame, recording);

      return await active.result.future;
    } on MontyCrashedError catch (error) {
      _fail(error);
      rethrow;
    } finally {
      recording?.finish(dead: !isAlive);
      _active = null;
    }
  }

  @override
  Future<void> get resourceRelease => _released.future;

  @override
  Future<void> close({Duration? timeout}) {
    recorder?.close();
    if (!_ending) {
      if (_active != null) {
        kill();
      } else {
        _ending = true;
        _gracefulClose = true;
        _bindings.close(_handle);
      }
    }

    return timeout == null
        ? _released.future
        : _released.future.timeout(timeout);
  }

  @override
  void kill() {
    if (!_ending || _gracefulClose) {
      _fail(crashedError(CrashCause.killed));
    }
  }

  void _receive(Object? message) {
    if (message == 3) {
      _endRecording(this);
      _ending = true;
      _gracefulClose = false;
      _port.close();
      if (!_released.isCompleted) _released.complete();
      final active = _active;
      if (active != null && !active.hasOutcome) {
        _fail(crashedError(CrashCause.vanished));
      }

      return;
    }
    if (_ending) return;
    _receiveTurn(message);
  }

  void _receiveTurn(Object? message) {
    final active = _active;
    try {
      if (active == null) {
        _receiveOrphan(this, message);

        return;
      }
      if (message is Uint8List) {
        active.add(message);
      } else if (message is int &&
          _isOutcome(message, typedFailures: _typedFailures)) {
        if (message != 0) _ending = true;
        active.finish(message);
      } else {
        throw StateError('Malformed native reply.');
      }
    } on Object catch (error) {
      _fail(crashedError(CrashCause.protocol, detail: '$error'));
    }
  }

  void _fail(MontyCrashedError error) {
    recorder?.close();
    final crash = _crash ??= error;
    final stop = !_ending || _gracefulClose;
    _gracefulClose = false;
    _ending = true;
    _active?.fail(crash);
    if (stop) _bindings.cancel(_handle);
  }
}

bool _isOutcome(int outcome, {required bool typedFailures}) =>
    (outcome >= 0 && outcome <= 2) ||
    (typedFailures && outcome >= 10 && outcome <= 12);

bool _isFatalOutcome(int outcome) => outcome >= 10 && outcome <= 12;

/// Handles a reply that arrived with no turn active.
void _receiveOrphan(InProcessChannel channel, Object? message) {
  if (!channel._typedFailures) throw StateError('Unsolicited native reply.');
  if (message is Uint8List) {
    // A startup crash arrives as a frame before its typed outcome.
    channel._orphanFrame = message;

    return;
  }
  if (message is int && _isFatalOutcome(message)) {
    _failOrphan(channel, message);

    return;
  }
  throw StateError('Unsolicited native reply.');
}

/// Fails a typed channel whose startup crash arrived before any turn.
void _failOrphan(InProcessChannel channel, int outcome) {
  final detail = _fatalDetail(channel._orphanFrame);
  channel
    .._orphanFrame = null
    .._fail(crashedError(_fatalCause(outcome), detail: detail));
}

/// The fatal message in [bytes], when its last event is a `FatalError`.
String? _fatalDetail(Uint8List? bytes) {
  if (bytes == null) return null;
  final frames = Frame.split(bytes);
  final terminal = frames.map(FrameScan.decodeChildEvent).lastOrNull;

  return terminal != null && terminal.hasFatalError()
      ? terminal.fatalError.message
      : null;
}

CrashCause _fatalCause(int outcome) => switch (outcome) {
  10 => CrashCause.outOfMemory,
  11 => CrashCause.killed,
  12 => CrashCause.vanished,
  _ => CrashCause.fatal,
};

void _endRecording(InProcessChannel channel) => channel.recorder?.close();

void _dispatch(
  InProcessChannel channel,
  Uint8List frame,
  SentRecording? recording,
) {
  channel._recordingZone = Zone.current;
  try {
    if (channel._bindings.dispatch(channel._handle, frame) != 0) {
      throw StateError('The native worker rejected dispatch.');
    }
    recording?.sent(success: true);
  } on Object catch (error) {
    recording?.sent(success: false);
    channel._fail(crashedError(CrashCause.vanished, detail: '$error'));
  }
}

final class _NativeTurn {
  _NativeTurn(this._onPrint, this._recording);

  final result = Completer<pb.ChildEvent>();
  bool hasOutcome = false;

  final PrintHandler? _onPrint;
  final SentRecording? _recording;
  final _events = <pb.ChildEvent>[];

  void add(Uint8List bytes) {
    if (hasOutcome) throw StateError('Native bytes follow the outcome.');
    for (final frame in Frame.split(bytes)) {
      final event = FrameScan.decodeChildEvent(frame);
      _recording?.event(event);
      _events.add(event);
    }
  }

  void finish(int outcome) {
    if (hasOutcome) throw StateError('Duplicate native outcome.');
    hasOutcome = true;
    unawaited(_deliver(outcome));
  }

  void fail(Object error, [StackTrace? stackTrace]) {
    if (!result.isCompleted) {
      result.completeError(error, stackTrace ?? StackTrace.current);
    }
  }

  Future<void> _deliver(int outcome) async {
    try {
      final terminal = _terminal();
      Object? printError;
      StackTrace? printStack;
      for (final event in _events.take(_events.length - 1)) {
        try {
          if (printError == null) await _onPrint?.call(event.print);
        } on Object catch (error, stackTrace) {
          printError = error;
          printStack = stackTrace;
        }
      }
      if (printError != null) {
        fail(printError, printStack);

        return;
      }
      _complete(terminal, outcome);
    } on Object catch (error, stackTrace) {
      fail(error, stackTrace);
    }
  }

  void _complete(pb.ChildEvent terminal, int outcome) {
    if (terminal.hasFatalError()) {
      throw crashedError(
        _fatalCause(outcome),
        detail: terminal.fatalError.message,
      );
    }
    if (outcome >= 10) throw crashedError(CrashCause.protocol);
    if (outcome == 2) throw crashedError(CrashCause.fatal);
    if (!result.isCompleted) result.complete(terminal);
  }

  pb.ChildEvent _terminal() {
    final terminal = _events.lastOrNull;
    final invalid =
        terminal == null ||
        terminal.hasPrint() ||
        terminal.whichKind() == pb.ChildEvent_Kind.notSet ||
        _events.take(_events.length - 1).any((event) => !event.hasPrint());
    if (invalid) throw crashedError(CrashCause.protocol);

    return terminal;
  }
}

void _checkProtocolVersion(int protocol) {
  if (protocol < 7 || protocol > 8) {
    throw crashedError(
      CrashCause.fatal,
      detail:
          'worker speaks protocol $protocol; '
          'this driver speaks protocol 7 to 8',
    );
  }
}
