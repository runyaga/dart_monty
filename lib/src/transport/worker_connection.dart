/// The turn logic of the browser channel, independent of `dart:js_interop`.
///
/// The Worker delivers each turn as one batch: the Print frames of the turn
/// and then the turn-ending frame, with dmw_last_outcome() beside them.
/// `_finishTurn` decodes that batch and awaits every Print callback before it
/// returns the turn-ending event. A trap poisons the instance.
/// `worker_channel.dart` binds the connection; tests bind it to a fake
/// [WorkerPort] on every compiler.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/frame.dart';
import 'package:dart_monty/src/protocol/frame_scan.dart';
import 'package:dart_monty/src/protocol/monty_error.dart'
    show MontyCrashedErrorInternal;
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';

/// The protocol version this driver speaks: upstream monty-proto's
/// `PROTOCOL_VERSION` at the pinned tag.
// worker_connection_test.dart checks the pinned protocol version.
// ignore: unnecessarily-public-code
const int workerProtocolVersion = 7;

/// The oldest protocol version this driver still serves: upstream
/// monty-proto's `MIN_SUPPORTED_PROTOCOL_VERSION` at the pinned tag. A peer
/// in the window [_minimumSupportedWorkerProtocolVersion] to
/// [workerProtocolVersion] is served; one outside it is refused.
const int _minimumSupportedWorkerProtocolVersion = 7;

/// How long [WorkerConnection.close] waits for the `Shutdown` reply before it
/// terminates the Worker: upstream's `SHUTDOWN_EXIT_GRACE`, which its pool
/// gives an idle worker it closes.
const Duration workerCloseGrace = Duration(milliseconds: 500);

/// One message from the Worker, every field optional: the ready reply
/// (`ready`, `error`, `jspi`, `protocol`), a turn reply (`events`, `outcome`)
/// or a trap (`trap`, `stderr`).
///
/// The `print` field belongs to an older streaming host: the shipped worker
/// posts no separate print message and expects no acknowledgement.
typedef WorkerMessage = ({
  bool? ready,
  String? error,
  bool? jspi,
  int? protocol,
  Uint8List? events,
  int? outcome,
  String? trap,
  String? stderr,
  Uint8List? print,
});

/// The first message of a Worker that failed to start, with [error].
WorkerMessage workerFailure(String error) => _failureMessage(error);

WorkerMessage _failureMessage(String error) => (
  ready: false,
  error: error,
  jspi: null,
  protocol: null,
  events: null,
  outcome: null,
  trap: null,
  stderr: null,
  print: null,
);

/// `dmw_last_outcome()` after a turn that leaves the instance usable.
// spec_proto_utf8_test.dart supplies successful worker reply outcomes.
// ignore: unnecessarily-public-code
const int outcomeContinue = 0;

/// `dmw_last_outcome()` after a turn that shut the instance down.
// worker_connection_test.dart supplies shutdown reply outcomes.
// ignore: unnecessarily-public-code
const int outcomeShutdown = 1;

/// The protocol a Worker greeting may be served with, or null when it is
/// refused.
///
/// Without an [expectedProtocol] the accepted window runs from
/// [_minimumSupportedWorkerProtocolVersion] to [workerProtocolVersion]
/// inclusive. An [expectedProtocol] is an exact expectation, not a maximum:
/// only that version is served, whatever the window says.
int? _acceptedProtocol(int? protocol, int? expectedProtocol) {
  if (protocol == null) return null;
  if (expectedProtocol != null) {
    return protocol == expectedProtocol ? protocol : null;
  }

  return protocol >= _minimumSupportedWorkerProtocolVersion &&
          protocol <= workerProtocolVersion
      ? protocol
      : null;
}

/// The detail a refused protocol reports: the protocol the Worker spoke, and
/// the versions this driver serves.
///
/// Without an [expectedProtocol] the versions are the window, from
/// [_minimumSupportedWorkerProtocolVersion] to [workerProtocolVersion]; with
/// one, they are that exact version.
String _protocolRefusal(int? protocol, int? expectedProtocol) {
  final spoken = protocol == null ? 'null' : '$protocol';
  final served = expectedProtocol == null
      ? '$_minimumSupportedWorkerProtocolVersion to $workerProtocolVersion'
      : '$expectedProtocol';

  return 'worker speaks protocol $spoken; this driver speaks protocol $served';
}

/// [MontyChannel] over a [WorkerPort]: one turn at a time.
///
/// The binding feeds every Worker message to [onReply], [onTrap] or
/// [onWorkerError]. A trap, a worker error, a `FatalError` or a torn reply
/// kills the connection for good; a replacement is a new Worker.
final class WorkerConnection with RecordedChannel implements MontyChannel {
  WorkerConnection._(
    WorkerPort port, {
    required this.jspi,
    required this.protocol,
    required Duration closeGrace,
  }) : _port = port,
       _prints = _PrintQueue(port),
       _closeGrace = closeGrace;

  /// Accepts the Worker behind [port] from its first message, [hello].
  ///
  /// A Worker that did not start is terminated and this throws
  /// [MontyCrashedError] with [CrashCause.vanished].
  ///
  /// Without an [expectedProtocol] the Worker is accepted when it speaks a
  /// supported protocol: from [_minimumSupportedWorkerProtocolVersion] to
  /// [workerProtocolVersion] inclusive. A ready greeting with no protocol, or
  /// one outside that window, is refused before any `Configure`: the Worker is
  /// terminated and this throws [CrashCause.fatal].
  ///
  /// An [expectedProtocol] is an exact expectation, not a maximum: the
  /// Worker is accepted only when it speaks exactly that protocol, including
  /// a version outside the default window.
  ///
  /// The accepted connection reports the protocol the greeting named, in
  /// [protocol]; it is not the expectation.
  factory WorkerConnection.accept(
    WorkerPort port,
    WorkerMessage hello, {
    required int? expectedProtocol,
    required Duration closeGrace,
  }) {
    if (hello.ready != true) {
      port.terminate();
      throw crashedError(
        CrashCause.vanished,
        detail: hello.error ?? 'the Worker did not start',
      );
    }
    final protocol = hello.protocol;
    final accepted = _acceptedProtocol(protocol, expectedProtocol);
    if (accepted == null) {
      port.terminate();
      throw crashedError(
        CrashCause.fatal,
        detail: _protocolRefusal(protocol, expectedProtocol),
      );
    }

    return WorkerConnection._(
      port,
      jspi: hello.jspi ?? false,
      protocol: accepted,
      closeGrace: closeGrace,
    );
  }

  /// Whether `dmw_dispatch` runs under JSPI (`WebAssembly.promising`).
  final bool jspi;

  /// The protocol version the Worker's greeting named: the version this
  /// connection was accepted for.
  final int protocol;

  final WorkerPort _port;
  final Duration _closeGrace;

  Completer<pb.ChildEvent>? _pending;
  final _PrintQueue _prints;
  PrintHandler? _onPrint;
  Zone? _turnZone;

  MontyCrashedError? _crash;
  (Object, StackTrace)? _terminationFailure;
  bool _closed = false;
  bool _inTurn = false;
  Future<void>? _closing;

  /// Bytes received but not yet acknowledged.
  ///
  /// Zero for the shipped worker, which posts no separate print message.
  int get pendingPrintBytes => _prints.pendingBytes;

  @override
  bool get isAlive => _crash == null && !_closed && _closing == null;

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) async {
    _checkUsable();
    // Callbacks remain inside this turn, including while the terminal reply
    // waits for their completion; a callback must not start another turn.
    if (_inTurn) throw StateError('one turn at a time');
    final frame = Frame.encode(request);
    _inTurn = true;
    _turnZone = Zone.current;
    try {
      _onPrint = onPrint;
      final pending = _pending = Completer<pb.ChildEvent>();
      _port.post(frame);
      recordFrame(recorder, frame.length, 'sent');
      recorder?.beginTurn(request);

      return await pending.future;
    } finally {
      _pending = null;
      _inTurn = false;
      _onPrint = null;
      _turnZone = null;
    }
  }

  /// Routes any Worker message after the first: a trap, or a turn reply.
  void onMessage(WorkerMessage message) {
    // JS interop callbacks arrive outside the turn's error zone.
    (_turnZone ?? Zone.current).run(() => _routeMessage(this, message));
  }

  /// Delivers a turn reply: framed events and `dmw_last_outcome()`.
  // spec_proto_utf8_test.dart delivers framed worker replies.
  // ignore: unnecessarily-public-code
  void onReply(Uint8List events, int outcome) {
    final pending = _pending;
    if (pending == null) return;
    if (_closing != null && !_inTurn) {
      _pending = null;
      pending.complete(pb.ChildEvent());

      return;
    }
    unawaited(_completeWorkerReply(this, pending, events, outcome));
  }

  /// Only the allocator's final stderr line identifies an out-of-memory trap.
  // worker_connection_test.dart supplies worker traps and allocator stderr.
  // ignore: unnecessarily-public-code
  void onTrap(String message, {required String? stderr}) {
    final last = stderr
        ?.split('\n')
        .where((line) => line.isNotEmpty)
        .lastOrNull;
    final oom =
        last != null &&
        RegExp(
          r'^monty worker: allocation of \d+ bytes (exceeds the memory limit|failed)$',
        ).hasMatch(last);
    _die(
      oom ? CrashCause.outOfMemory : CrashCause.vanished,
      message,
      stderr: stderr,
    );
  }

  /// The Worker raised an error outside a turn reply.
  void onWorkerError(String message) => _die(CrashCause.vanished, message);

  @override
  Future<void> close() {
    if (_terminationFailure case (final error, final stack)) {
      return Future.error(error, stack);
    }
    final closing = _closing;
    if (closing != null) return closing;
    if (!isAlive) return Future.value();
    if (_inTurn) {
      kill();

      return Future.value();
    }

    return _closing = _shutdown();
  }

  @override
  void kill() {
    _checkTermination(this);
    recorder?.close();
    if (_crash != null || _closed) return;
    _die(CrashCause.killed, null);
  }

  Future<void> _shutdown() async {
    recorder?.close();
    final reply = _pending = Completer<pb.ChildEvent>();
    final frame = Frame.encode(pb.ParentRequest(shutdown: pb.Shutdown()));
    _port.post(frame);
    recordFrame(recorder, frame.length, 'sent');
    try {
      await reply.future.timeout(_closeGrace);
    } on Object {
      // No reply within the grace, or the Worker died: terminate regardless.
    }
    _pending = null;
    if (_crash == null) {
      _closed = true;
      _terminateConnection(this);
    }
  }

  void _checkUsable() {
    final crash = _crash;
    if (crash != null) {
      throw repeatCrash(crash);
    }
    if (_closed || _closing != null) throw StateError('channel is closed');
  }

  Future<pb.ChildEvent> _finishTurn(
    Uint8List events,
    int outcome,
    PrintHandler? onPrint,
  ) async {
    final List<Uint8List> bodies;
    try {
      bodies = Frame.split(events);
    } on FrameException catch (e) {
      throw _die(CrashCause.vanished, 'unreadable turn reply: $e');
    }
    for (final body in bodies) {
      final (event, unreadable) = _decode(body);
      if (event == null) {
        // The frame arrived whole: the Worker misbehaved, it did not die
        // (upstream's `FrameError::Decode` arm).
        throw _die(
          CrashCause.protocol,
          'invalid payload from worker: ${unreadable?.reason}',
        );
      }
      recordFrame(recorder, Frame.prefixLength + body.length, 'received');
      recorder?.event(event);
      switch (event.whichKind()) {
        case pb.ChildEvent_Kind.print:
          await _PrintDelivery(
            () => _crash,
            _die,
          ).deliver(event.print, onPrint);
        case pb.ChildEvent_Kind.fatalError:
          throw _die(CrashCause.fatal, event.fatalError.message);
        case _:
          if (outcome == outcomeShutdown) {
            _closed = true;
            _terminateConnection(this);
          } else if (outcome != outcomeContinue) {
            throw _die(CrashCause.fatal, 'turn ended with outcome $outcome');
          }

          return event;
      }
    }
    throw _die(CrashCause.vanished, 'turn reply without a turn-ending event');
  }

  /// Marks the connection dead, terminates the Worker and fails any turn in
  /// flight. Returns the error for the caller to throw.
  MontyCrashedError _die(
    CrashCause cause,
    String? message, {
    String? stderr,
    Object? failure,
  }) {
    recorder?.close();
    final crash = _crash ??= crashedError(
      cause,
      detail: message,
      stderrTail: stderr,
    );
    _failPending(this, failure ?? crash);

    _terminateConnection(this);

    return repeatCrash(crash);
  }
}

/// Delivers both streamed and terminal-frame prints with the same failure
/// handling. A callback that throws or kills the channel abandons the turn.
final class _PrintDelivery {
  const _PrintDelivery(this._readCrash, this._fail);

  final MontyCrashedError? Function() _readCrash;
  final void Function(CrashCause, String?, {Object? failure}) _fail;

  Future<void> deliver(pb.Print print, PrintHandler? onPrint) async {
    try {
      await onPrint?.call(print);
    } on Object catch (error) {
      _fail(CrashCause.killed, 'onPrint threw; turn abandoned', failure: error);
      rethrow;
    }
    final crash = _readCrash();
    if (crash != null) {
      throw repeatCrash(crash);
    }
  }
}

/// Serializes batches without blocking the connection's crash/kill path.
/// Queued buffers can be released even if the current callback never settles.
///
/// Compatibility support for an older streaming host: the shipped worker
/// delivers every print in the turn batch, so this queue stays empty.
final class _PrintQueue {
  _PrintQueue(this._port);

  int pendingBytes = 0;

  final WorkerPort _port;
  final _batches = Queue<Uint8List>();
  Completer<void>? _drained;

  Future<void> get settled => _drained?.future ?? Future.value();

  /// Releases queued buffers; an active callback still settles on its own.
  void clear() {
    _batches.clear();
    pendingBytes = 0;
  }

  void add(
    Uint8List batch,
    Completer<pb.ChildEvent> pending,
    Future<void> Function(pb.Print) deliver,
    void Function(Object) failed,
    TelemetryRecorder? recorder,
  ) {
    if (pending.isCompleted) return;
    _batches.add(batch);
    pendingBytes += batch.length;
    if (_drained != null) return;
    final drained = _drained = Completer<void>();
    unawaited(_drain(pending, deliver, failed, drained, recorder));
  }

  Future<void> reply(
    Completer<pb.ChildEvent> pending,
    Future<pb.ChildEvent> Function() finish,
  ) async {
    try {
      await settled;
      if (pending.isCompleted) return;
      final event = await finish();
      if (pending.isCompleted) return;
      pending.complete(event);
    } on Object catch (error, stack) {
      if (!pending.isCompleted) pending.completeError(error, stack);
    }
  }

  Future<void> _drain(
    Completer<pb.ChildEvent> pending,
    Future<void> Function(pb.Print) deliver,
    void Function(Object) failed,
    Completer<void> drained,
    TelemetryRecorder? recorder,
  ) async {
    try {
      while (_batches.isNotEmpty && !pending.isCompleted) {
        final batch = _batches.removeFirst();
        final List<Uint8List> bodies;
        try {
          bodies = Frame.split(batch);
        } on FrameException catch (e) {
          throw crashedError(
            CrashCause.vanished,
            detail: 'unreadable streamed Print batch: $e',
          );
        }
        for (final body in bodies) {
          final printed = _streamedPrint(body, recorder);
          await deliver(printed);
        }
        if (!pending.isCompleted) {
          pendingBytes -= batch.length;
          _port.acknowledge(batch.length);
        }
      }
    } on Object catch (error) {
      if (!pending.isCompleted) failed(error);
    } finally {
      clear();
      _drained = null;
      drained.complete();
    }
  }
}

/// The page's handle on one Worker.
abstract interface class WorkerPort implements _PrintAcknowledgement {
  /// Posts one request frame to the Worker.
  // worker_connection_test.dart implements request-frame capture.
  // ignore: unnecessarily-public-code
  void post(Uint8List frame);

  /// Stops the Worker immediately, mid-turn or not.
  // worker_connection_test.dart implements worker termination capture.
  // ignore: unnecessarily-public-code
  void terminate();
}

abstract interface class _PrintAcknowledgement {
  /// Acknowledges bytes only after their print callbacks have settled.
  ///
  /// Compatibility support for an older streaming host: the shipped worker
  /// posts no separate print message and expects no acknowledgement.
  // worker_connection_test.dart implements print-byte acknowledgement capture.
  // ignore: unnecessarily-public-code
  void acknowledge(int bytes);
}

/// A value produced once, on first use, and shared; a failure is not kept,
/// so the next use tries again. Holds the page's compiled wasm module.
final class OnceAsync<T> {
  /// Creates a holder that runs [_produce] on first use.
  OnceAsync(this._produce);

  final Future<T> Function() _produce;
  Future<T>? _value;
  int _runs = 0;

  /// The value: the first call starts [_produce], later calls share it.
  Future<T> get value => _value ??= _run();

  /// How many times [_produce] has been started.
  int get runs => _runs;

  Future<T> _run() async {
    _runs++;
    try {
      return await _produce();
    } on Object {
      _value = null;
      rethrow;
    }
  }
}

/// One event decoded as upstream decodes it, or why it cannot be.
(pb.ChildEvent?, FrameDecodeException?) _decode(Uint8List body) {
  try {
    return (FrameScan.decodeChildEvent(body), null);
  } on FrameDecodeException catch (e) {
    return (null, e);
  }
}

/// Decode and charge each complete streamed frame before callback delivery.
pb.Print _streamedPrint(Uint8List body, TelemetryRecorder? recorder) {
  final (event, _) = _decode(body);
  if (event == null || event.whichKind() != pb.ChildEvent_Kind.print) {
    throw crashedError(
      CrashCause.protocol,
      detail: 'invalid streamed Print frame',
    );
  }
  recordFrame(recorder, Frame.prefixLength + body.length, 'received');

  return event.print;
}

void _checkTermination(WorkerConnection connection) {
  if (connection._terminationFailure case (final error, final stack)) {
    Error.throwWithStackTrace(error, stack);
  }
}

void _terminateConnection(WorkerConnection connection) {
  _checkTermination(connection);
  try {
    connection._port.terminate();
  } on Object catch (error, stack) {
    connection._terminationFailure = (error, stack);
    rethrow;
  }
}

void _routeMessage(WorkerConnection connection, WorkerMessage message) {
  if (message.trap case final trap?) {
    connection.onTrap(trap, stderr: message.stderr);
  } else if (message.print case final batch?) {
    _deliverStreamed(connection, batch);
  } else if (message.events case final events?) {
    connection.onReply(events, message.outcome ?? -1);
  } else {
    connection.onWorkerError('unrecognised Worker message');
  }
}

void _deliverStreamed(WorkerConnection connection, Uint8List batch) {
  final pending = connection._pending;
  if (pending == null) return;
  final delivery = _PrintDelivery(() => connection._crash, connection._die);
  connection._prints.add(
    batch,
    pending,
    (print) {
      connection.recorder?.event(pb.ChildEvent(print: print));

      return delivery.deliver(print, connection._onPrint);
    },
    (error) => _failPrintDelivery(delivery, error),
    connection.recorder,
  );
}

Future<void> _completeWorkerReply(
  WorkerConnection connection,
  Completer<pb.ChildEvent> pending,
  Uint8List events,
  int outcome,
) => connection._prints.reply(
  pending,
  () => connection._finishTurn(events, outcome, connection._onPrint),
);

void _failPending(WorkerConnection connection, Object error) {
  connection._prints.clear();
  final pending = connection._pending;
  connection._pending = null;
  if (pending != null && !pending.isCompleted) {
    pending.completeError(error, StackTrace.current);
  }
}

void _failPrintDelivery(_PrintDelivery delivery, Object error) =>
    delivery._fail(
      error is MontyCrashedError ? error.cause : CrashCause.killed,
      'print delivery failed',
      failure: error,
    );
