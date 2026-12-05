/// The native channel: a worker process speaking framed monty-proto over its
/// stdin and stdout.
///
/// The process is spawned from plain Dart with `dart:io`, never from Rust
/// inside the VM, which would race the VM's own SIGCHLD handling.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dart_monty/src/protocol/frame.dart';
import 'package:dart_monty/src/protocol/frame_scan.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/byte_tail.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_metrics.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';
import 'package:meta/meta.dart';

/// The worker's exit code when its allocator's hard limit is breached:
/// upstream's `OOM_EXIT_CODE`.
// process_channel_test.dart checks allocator exits.
// ignore: unnecessarily-public-code
const int workerOomExitCode = 65;

/// Wraps an injected process so tests can order replies, flushes and exits.
@visibleForTesting
// process_channel_flush_test.dart injects ordered process I/O.
// ignore: unnecessarily-public-code, unused-code
ProcessChannel processChannelForTesting(Process process) =>
    ProcessChannel._(process);

/// A [MontyChannel] over a worker process's stdio.
///
/// Every channel is in [live] from spawn until its process has exited,
/// because Dart has no kill-on-drop: a channel that is never closed keeps
/// its worker running, and the worker's open pipes keep this process from
/// exiting.
final class ProcessChannel
    with RecordedChannel
    implements MontyChannel, ChannelReleaseEvidence {
  ProcessChannel._(this._process) : _stderr = ByteTail(_process.stderr, 4096) {
    _events = EventQueue(
      _process.stdout,
      limit: readAheadLimit,
      drainAllowance: drainAllowance,
      onDesync: () => _process.kill(ProcessSignal.sigkill),
    ).._onPing = (size) => _sendPong(this, size);
    _live.add(this);
    // The reaper is retained and observed at once, not fired and
    // forgotten: it must finish whether or not a close ever joins it, and
    // a failure of its own must not escape uncaught.
    _reap = _reapOnExit()..ignore();
    unawaited(_absorbFailure(_process.stdin.done));
  }

  /// How long, after the worker exits, each of its pipes may take to end
  /// before this channel stops listening to it.
  ///
  /// The exit code can arrive before the last of the output, so the
  /// channel waits; a process that inherited a pipe can hold it open
  /// forever, so the wait is bounded.
  // process_channel_cleanup_test.dart advances the drain deadline.
  // ignore: unnecessarily-public-code
  static const Duration pipeDrainGrace = Duration(seconds: 1);

  /// How many wire bytes of completed, undelivered frames the channel holds
  /// before it stops reading the worker's stdout.
  ///
  /// The bound holds whether or not a turn is reading: during a turn,
  /// between turns, and while the caller holds a snapshot. The pipe then
  /// fills and the worker blocks on its write, as upstream's pool, which
  /// reads on demand, makes it. The frame being received when the limit is
  /// passed still completes, whatever its size up to [Frame.maxLength]:
  /// pausing inside it would deadlock a valid large result.
  ///
  /// Reading pauses only between deliveries of the stdout stream, and the
  /// VM can hand over up to about 4 MiB of the pipe as one delivery when the
  /// worker keeps writing while it reads. So the read-ahead can pass the
  /// limit by the delivery that crossed it and the one that completed the
  /// frame in flight, plus up to two frames: [readAhead]'s `bound`.
  // pool_session_io_test.dart waits for the queue limit.
  // ignore: unnecessarily-public-code
  static const int readAheadLimit = 4 * 1024 * 1024;

  /// How far past [readAheadLimit] the channel reads once the worker has
  /// exited or a request could not be sent: room for what a pipe holds.
  ///
  /// Reading what is left lets the frames a dead worker wrote last (a
  /// `FatalError`, a turn's end) arrive; the allowance keeps a process that
  /// inherited stdout and keeps writing from growing the queue without
  /// bound.
  // process_channel_test.dart checks the drain bound.
  // ignore: unnecessarily-public-code
  static const int drainAllowance = 1024 * 1024;

  /// How long a worker that ended its output may take to exit before it is
  /// killed: upstream's `FATAL_EXIT_GRACE`, and one second on Windows.
  ///
  /// Long enough that an exit code such as 65 is read, not overwritten by
  /// the kill's signal. A Windows worker can take longer than 100 ms to
  /// exit after its FatalError.
  static final Duration _fatalExitGrace = Platform.isWindows
      ? const Duration(seconds: 1)
      : const Duration(milliseconds: 100);

  /// How long [close] waits for the worker to exit after `Shutdown`:
  /// upstream's `SHUTDOWN_EXIT_GRACE`.
  static const Duration _shutdownGrace = Duration(milliseconds: 500);

  static final Set<ProcessChannel> _live = {};

  /// Every channel whose worker process has not yet exited.
  // real_pool_vm_test.dart checks process ownership.
  // ignore: unnecessarily-public-code
  static Set<ProcessChannel> get live => UnmodifiableSetView(_live);

  final _released = Completer<void>();
  final Process _process;
  late final EventQueue _events;
  final ByteTail _stderr;
  MontyCrashedError? _crash;
  bool _killed = false;
  bool _stopRequested = false;

  /// Whether the request in flight is not yet all written, or could not
  /// be: a worker found gone then was lost while sending it (upstream's
  /// context).
  bool _unsent = false;
  bool _closed = false;
  bool _busy = false;
  Zone _recordingZone = Zone.current;
  bool _exited = false;
  Future<void>? _closing;

  /// The reaper's work, observed at once and joined by [close]: it must
  /// finish whether or not a close ever waits for it, and a failure of
  /// its own must not escape uncaught.
  Future<void>? _reap;

  /// The cleanup a failed send started, observed at once and joined by
  /// [close] for the same reason as [_reap].
  Future<void>? _sendCleanup;

  /// The channel's stderr drain, started at most once and shared by every
  /// cleanup path, crash and close alike: each [ByteTail.drain] waits a
  /// grace of its own, so two drains would leave the later grace still
  /// running after the first was waited for.
  Future<void>? _stderrDrain;

  /// Starts a worker as [launch] describes.
  ///
  /// The worker gets an empty environment, plus `SystemRoot` on Windows (see
  /// [workerEnvironment]). Throws [MontyCrashedError] ([spawnError]) if it
  /// cannot start, naming the executable and the OS error as upstream's
  /// `PoolError::Spawn` does (monty-pool 1.1.0 worker.rs:152).
  static Future<ProcessChannel> spawn(
    WorkerLaunch launch,
  ) async {
    final (path, args) = launchCommand(launch);
    final Process process;
    try {
      process = await _startProcess(path, args);
    } on ProcessException catch (e) {
      throw spawnError('$path: ${osErrorText(e.message, e.errorCode)}');
    }

    return ProcessChannel._(process);
  }

  /// The worker's process id.
  int get pid => _process.pid;

  @override
  int get telemetryPid => pid;

  /// Completes with the worker's exit code.
  // process_channel_test.dart checks process termination.
  // ignore: unnecessarily-public-code
  Future<int> get exitCode async {
    await resourceRelease;

    return _process.exitCode;
  }

  /// Wire bytes of the frames received and not yet read by a turn: `now`,
  /// the most it has been, `peak`, and the most it can be, `bound`
  /// ([EventQueue.peakReadAhead]); and whether reading the worker's stdout is
  /// `paused` at the limit.
  @visibleForTesting
  // process_channel_flush_test.dart reads the read-ahead state.
  // ignore: unnecessarily-public-code
  ({int now, int peak, int bound, bool paused}) get readAhead => (
    now: _events.readAhead,
    peak: _events.peakReadAhead.peak,
    bound: _events.peakReadAhead.bound,
    paused: _events._subscription?.isPaused ?? false,
  );

  @override
  bool get isAlive =>
      _crash == null && !_closed && !_killed && !_exited && _events.isOpen;

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) async {
    _checkTurn(busy: _busy, closed: _closed, crash: _crash);
    final frame = Frame.encode(request);
    final turn = _ProcessTurn(this, request);
    _busy = true;
    try {
      // The add is synchronous, so the frame is queued at once. Until it
      // is all written the request counts as unsent, as upstream sends a
      // request whole before it reads: a worker lost meanwhile was lost
      // while sending it.
      _unsent = true;
      final written = turn.write(frame);
      _sendCleanup = _endOutputIfUnsent(written, _events)..ignore();
      // Read while the request is still being written: a worker paused on
      // a full stdout reads no stdin until the parent reads again, so a
      // request larger than the pipe would otherwise never be sent. A
      // request that was not sent ends the turn as a crash, whatever was
      // read.
      final event = await turn.read(onPrint);

      // _flushed catches every failure, so nothing can go uncaught here.
      // ignore: avoid-uncaught-future-errors
      return await written ? event : throw await _crashed();
    } finally {
      _busy = false;
      turn.finish();
    }
  }

  @override
  Future<void> get resourceRelease => _released.future;

  @override
  Future<void> close({Duration? timeout}) async {
    final limit = timeout ?? _shutdownGrace + pipeDrainGrace;
    final closing = _closing ??= _closeBounded(this, limit);
    try {
      await closing.timeout(limit, onTimeout: kill);
    } finally {
      _events.cancel();
    }
  }

  @override
  void kill() {
    recorder?.close();
    if (_killed) return;
    _killed = true;
    _killProcess(this);
    _events.cancel();
  }

  /// The channel's crash, recorded once: the first cause seen wins.
  ///
  /// [fatal] is a `FatalError`'s message. Otherwise the worker's exit code
  /// decides, read within [_fatalExitGrace] before the worker is killed.
  Future<MontyCrashedError> _crashed({String? fatal}) async {
    recorder?.close();
    final recorded = _crash;
    if (recorded != null) return recorded;
    final code = await _exitWithin(this, _fatalExitGrace);
    final cause = _crashCause(fatal, code, killed: _killed);
    // The drain is shared with a close: both must join the same one, or the
    // later grace would still be running after the earlier was waited for.
    await (_stderrDrain ??= _stderr.drain(pipeDrainGrace));
    final tail = _stderr.text;

    return _crash ??= crashedError(
      cause,
      exitCode: code,
      detail:
          fatal ?? (_killed ? 'killed by the parent' : _events._describeEnd()),
      stderrTail: tail.isEmpty ? null : tail,
      context: _unsent ? sendingRequest : null,
    );
  }

  Future<void> _close(Future<void> deadline) async {
    recorder?.close();
    if (_busy) {
      // The turn itself is not awaited: an onPrint may hold it for as long
      // as the user likes. The kill ends the worker at once; below, only
      // the pipes' cleanup is waited for.
      kill();
      await Future.any<void>([_settled(_process.exitCode), deadline]);
    } else {
      final wasAlive = isAlive;
      _closed = true;
      if (wasAlive) {
        await Future.any<void>([
          deadline,
          _shutdown(this).timeout(
            _shutdownGrace,
            onTimeout: () {
              _killProcess(this);

              return resourceRelease;
            },
          ),
        ]);
      } else {
        await Future.any<void>([
          _settled(_exitWithin(this, _shutdownGrace)),
          deadline,
        ]);
      }
      _events.cancel();
    }
    await Future.any<void>([deadline, _joinProcessCleanup(this)]);
  }

  Future<void> _reapOnExit() async {
    await _process.exitCode;
    _exited = true;
    _released.complete();
    if (!_busy) _recordingZone.run(() => recorder?.close());
    _live.remove(this);
    await _events.endWithin(pipeDrainGrace);
  }
}

/// A native turn's observation of the request write and concurrent replies.
final class _ProcessTurn {
  _ProcessTurn(this._channel, pb.ParentRequest request)
    : _recording = switch (_channel.recorder) {
        final observer? => SentRecording(observer, request),
        null => null,
      } {
    _channel._recordingZone = Zone.current;
  }

  final ProcessChannel _channel;
  final SentRecording? _recording;

  Future<bool> write(List<int> frame) async {
    final flushed = await _written(
      _channel.isAlive,
      _channel._process.stdin,
      frame,
    );
    // Process exit destroys stdin. If that beats the pipe's write error,
    // the socket's done event can resolve flush successfully with bytes
    // still unsent. Only a flush observed before exit confirms the send.
    final sent = flushed && !_channel._exited;
    _channel._unsent = !sent;
    if (sent) {
      recordFrame(_channel.recorder, frame.length, 'sent');
    }
    _recording?.sent(success: sent);

    return sent;
  }

  void finish() => _recording?.finish(dead: !_channel.isAlive);

  /// Reads events up to the turn's end, handing each `Print` to [onPrint]
  /// and awaiting it before reading on: while it waits, the read-ahead
  /// fills to [ProcessChannel.readAheadLimit] and the worker then blocks
  /// on its write.
  ///
  /// An [onPrint] that throws does not desynchronise the stream: the rest
  /// of the turn is still read, then its first error is rethrown.
  Future<pb.ChildEvent> read(PrintHandler? onPrint) async {
    (Object, StackTrace)? printFailure;
    for (;;) {
      final event = await _nextEvent(_channel);
      if (event == null) throw await _channel._crashed();
      _recording?.event(event);
      final kind = event.whichKind();
      if (kind == pb.ChildEvent_Kind.fatalError) {
        throw await _channel._crashed(fatal: event.fatalError.message);
      }
      if (kind != pb.ChildEvent_Kind.print) {
        if (printFailure case (final error, final stack)) {
          Error.throwWithStackTrace(error, stack);
        }

        return event;
      }
      if (onPrint == null) continue;
      try {
        await onPrint(event.print);
      } on Object catch (error, stack) {
        printFailure ??= (error, stack);
      }
    }
  }
}

/// A deliberate kill wins over the worker's fatal message and exit code.
CrashCause _crashCause(String? fatal, int code, {required bool killed}) =>
    switch ((fatal, code)) {
      _ when killed => CrashCause.killed,
      (String _, _) => CrashCause.fatal,
      (_, workerOomExitCode) => CrashCause.outOfMemory,
      _ => CrashCause.vanished,
    };

/// [channel]'s next event, or null once none can arrive. A whole frame
/// that does not decode means the worker misbehaved, not that it died
/// (upstream's `FrameError::Decode` arm): a protocol violation, and the
/// worker is discarded.
Future<pb.ChildEvent?> _nextEvent(ProcessChannel channel) async {
  try {
    return await _nextRecordedFrame(channel);
  } on FrameDecodeException catch (error) {
    final crash = channel._crash ??= crashedError(
      CrashCause.protocol,
      detail: 'invalid payload from worker: ${error.reason}',
    );
    channel.kill();
    throw crash;
  }
}

/// An OS error as Rust's `io::Error` displays it: [message], then
/// `(os error N)` when the OS gave a code.
@visibleForTesting
// process_channel_test.dart checks OS error formatting.
// ignore: unnecessarily-public-code
String osErrorText(String message, int code) =>
    code == 0 ? message : '$message (os error $code)';

/// The environment a worker starts with: empty, except `SystemRoot` on
/// Windows, without which Windows' own DLLs fail to initialise.
///
/// Upstream's pool does the same.
@visibleForTesting
// process_channel_test.dart checks Windows environment isolation.
// ignore: unnecessarily-public-code
Map<String, String> workerEnvironment({
  required bool isWindows,
  required Map<String, String> parent,
}) {
  final systemRoot = parent['SystemRoot'];

  return {if (isWindows && systemRoot != null) 'SystemRoot': systemRoot};
}

/// Ends [events] (after the usual drain grace) if [sending] fails: a worker
/// that cannot read its request may still hold stdout open, and the turn
/// reading it would otherwise wait forever.
Future<void> _endOutputIfUnsent(Future<bool> sending, EventQueue events) async {
  if (!await sending) await events.endWithin(ProcessChannel.pipeDrainGrace);
}

/// Whether [frame] was all written to [stdin] of a worker that was [alive].
Future<bool> _written(bool alive, IOSink stdin, List<int> frame) async =>
    alive && _added(stdin, frame) && await _flushed(stdin);

/// Whether [frame] could be added to [stdin]; false once it is closed.
bool _added(IOSink stdin, List<int> frame) {
  try {
    stdin.add(frame);

    return true;
  } on Object catch (_) {
    return false;
  }
}

/// Whether everything added to [stdin] was written.
Future<bool> _flushed(IOSink stdin) async {
  try {
    await stdin.flush();

    return true;
  } on Object catch (_) {
    return false;
  }
}

/// Awaits [done], a stdin's completion, discarding its failure.
///
/// A write to a dead worker fails at `stdin.done` as well as at the flush.
/// The turn that wrote reports it as a [MontyCrashedError], so this copy
/// must not escape as an unhandled error.
Future<void> _absorbFailure(Future<void> done) async {
  try {
    await done;
  } on Object catch (_) {
    // Reported by the turn that wrote.
  }
}

/// How a worker process is started.
sealed class WorkerLaunch {
  /// Base constructor for the launch kinds.
  const WorkerLaunch();
}

/// A worker executable at [path]: a contributor build, a test double, or a
/// bundled helper.
final class WorkerExecutable extends WorkerLaunch {
  /// Launches [path] with [args].
  // self_relaunch_test.dart supplies subprocess arguments.
  // ignore: never-passed-parameters
  const WorkerExecutable(this.path, {List<String> args = const []})
    : _args = args;

  /// The executable.
  // worker_locator_test.dart checks the selected executable path.
  // ignore: unnecessarily-public-code
  final String path;

  /// Its arguments. The worker itself takes none.
  final List<String> _args;

  @override
  String toString() => 'WorkerExecutable($path)';
}

/// This AOT executable, run again with [flag] so that
/// `runMontyWorkerIfChild` (lib/src/transport/worker/self_relaunch.dart) serves the
/// protocol in the copy.
///
/// For `dart build cli` apps that bundle the worker library. Under `dart run`
/// the executable is the Dart VM, which does not know the flag.
final class SelfRelaunch extends WorkerLaunch {
  /// The relaunch of this executable.
  const SelfRelaunch();

  /// The child's only argument. It selects the worker in
  /// `runMontyWorkerIfChild`.
  // self_relaunch_test.dart:_testFlaggedWorker passes it to spawned children.
  // ignore: unnecessarily-public-code
  static const String flag = '--dart-monty-core-worker';

  @override
  String toString() => 'SelfRelaunch()';
}

/// The executable and arguments [launch] runs.
@visibleForTesting
// self_relaunch_test.dart checks executable arguments.
// ignore: unnecessarily-public-code
(String, List<String>) launchCommand(WorkerLaunch launch) => switch (launch) {
  WorkerExecutable(:final path, :final _args) => (path, _args),
  SelfRelaunch() => (Platform.resolvedExecutable, const [SelfRelaunch.flag]),
};

/// The worker's stdout as decoded events, buffered until a turn reads them.
///
/// Visible for its own tests, which drive it with chosen chunk boundaries.
///
/// The subscription pauses at the next frame end past the configured limit
/// of completed event bytes, and it resumes once a reader takes the queue back
/// under it. A pause takes effect between deliveries, so the queue can also
/// hold the rest of the delivery that crossed the limit and of the one that
/// ended the frame in flight (see [peakReadAhead]).
@visibleForTesting
// process_channel_test.dart supplies chosen frame boundaries.
// ignore: unnecessarily-public-code
final class EventQueue {
  /// Reads [bytes] as frames, pausing past [limit] (past [limit] plus
  /// [drainAllowance] once draining); [onDesync] runs once if they stop
  /// being frames.
  // process_channel_test.dart constructs queues with default drain allowance.
  // ignore: unnecessarily-public-code
  EventQueue(
    Stream<List<int>> bytes, {
    required int limit,
    required void Function() onDesync,
    // process_channel_test.dart omits the drain allowance.
    // ignore: unnecessary-optional-parameters
    int drainAllowance = 0,
  }) : _onDesync = onDesync,
       _drainAllowance = drainAllowance,
       _bound = limit {
    _subscription = bytes.listen(_add, onDone: _end, onError: _fail);
  }

  /// Extra read-ahead allowed while draining (see [endWithin]).
  final int _drainAllowance;

  /// Called once if the stream stops being readable as frames.
  final void Function() _onDesync;

  /// Called immediately when a `Ping` liveness probe arrives on the stream.
  void Function(int pingBytes)? _onPing;

  final _decoder = FrameDecoder();
  final _queue = Queue<(pb.ChildEvent, int)>();
  StreamSubscription<List<int>>? _subscription;
  final _closed = Completer<void>();
  Completer<void>? _wake;
  Object? _error;

  /// The subscription's cancellation, started at most once and shared by
  /// every path that stops listening; observed at once, so its failure can
  /// surface through the close that joins it without escaping uncaught.
  Future<void>? _cancelling;

  /// The frame that arrived whole but did not decode, if one did.
  FrameDecodeException? _invalid;
  bool _ended = false;
  bool _cancelled = false;
  int _readAhead = 0;
  int _peakReadAhead = 0;
  int _largestDelivery = 0;
  int _largestFrame = 0;

  /// Pauses at a frame boundary after crossing the configured limit.
  bool _finishingFrame = false;

  /// The read-ahead at which reading pauses: the configured limit until
  /// [endWithin] first runs, then what was queued then (at least the limit)
  /// plus [_drainAllowance].
  int _bound;

  bool _draining = false;

  /// Wire bytes of the queued events.
  // process_channel_test.dart checks buffered wire bytes.
  // ignore: unnecessarily-public-code
  int get readAhead => _readAhead;

  /// The most [readAhead] has been, `peak`, and the most it can be given
  /// the deliveries and frames so far, `bound`: the read-ahead reading
  /// pauses at, plus twice the largest delivery and twice the largest frame.
  ///
  /// Reading is checked between deliveries. One delivery takes the queue
  /// from under the pause point to past it, completing any frame
  /// part-received before it; if it ends inside a frame, reading goes on
  /// until a delivery completes that frame, with whatever frames follow it
  /// in that delivery.
  // process_channel_test.dart checks peak queue bounds.
  // ignore: unnecessarily-public-code
  ({int peak, int bound}) get peakReadAhead => (
    peak: _peakReadAhead,
    bound: _bound + (_largestDelivery + _largestFrame) * 2,
  );

  /// Whether another event can still arrive.
  // process_channel_test.dart checks stream failure state.
  // ignore: unnecessarily-public-code
  bool get isOpen => !_ended && !_cancelled && _error == null;

  /// The next event, or null once none can arrive.
  ///
  /// Events decoded before the output ended are still returned; after
  /// [cancel], none are. A whole frame that did not decode is thrown as its
  /// [FrameDecodeException] once the events before it are taken; nothing
  /// after it is read.
  // process_channel_test.dart checks decoded event order.
  // ignore: unnecessarily-public-code
  Future<pb.ChildEvent?> next() async {
    for (;;) {
      if (_cancelled) return null;
      if (_queue.isNotEmpty) {
        final (event, size) = _queue.removeFirst();
        _readAhead -= size;
        TelemetryMetrics.frame.attribute(size, 'direction', 'received');
        if (_readAhead < _bound) _resume();

        return event;
      }
      final invalid = _invalid;
      if (invalid != null) throw invalid;
      if (_ended || _error != null) return null;
      final wake = Completer<void>();
      _wake = wake;
      await wake.future;
    }
  }

  /// Drops buffered events, ends any wait in [next] and stops listening, so
  /// a pipe some other process holds open cannot keep this one alive.
  ///
  /// Terminating the queue also settles every waiter of [endWithin] and
  /// stops its grace timer: no later end can still arrive. The
  /// subscription's cancellation is shared with every other path that
  /// stops listening and observed at once, so its failure surfaces through
  /// the cleanup that joins it instead of escaping uncaught.
  // process_channel_test.dart releases queue subscriptions.
  // ignore: unnecessarily-public-code
  void cancel() {
    _cancelled = true;
    _queue.clear();
    _readAhead = 0;
    if (!_closed.isCompleted) _closed.complete();
    (_cancelling ??= _subscription?.cancel() ?? Future.value()).ignore();
    _subscription = null;
    _wakeUp();
  }

  /// Waits up to [grace] for the output to end, then ends it: frames
  /// already received are still returned, and nothing more is read.
  ///
  /// Called once the worker has exited or a request could not be sent.
  /// Reading resumes up to the configured limit plus [_drainAllowance].
  /// The bound covers buffered pipe output while a descendant keeps writing.
  // process_channel_test.dart checks bounded draining.
  // ignore: unnecessarily-public-code
  Future<void> endWithin(Duration grace) async {
    if (!_draining) {
      _draining = true;
      // Relative to the queue, and to the frame in flight, which completes
      // whatever the bound: either can hold the queue past the limit, and
      // the frames behind them in the pipe must still arrive.
      _bound =
          math.max(_bound, _readAhead + _decoder.inFlightLength) +
          _drainAllowance;
    }
    if (_readAhead < _bound) _resume();
    await _closed.future.timeout(grace, onTimeout: () => null);
    if (_ended) return;
    _ended = true;
    // The same shared, observed cancellation [cancel] starts: concurrent
    // cleanups must not each leave a cancellation of their own.
    (_cancelling ??= _subscription?.cancel() ?? Future.value()).ignore();
    _subscription = null;
    _wakeUp();
  }

  /// Why the stream ended, for a crash report.
  String _describeEnd() {
    final error = _error;

    return error == null
        ? 'worker exited without ending the turn'
        : 'worker output unreadable: $error';
  }

  void _add(List<int> chunk) {
    if (_error != null) return;
    _largestDelivery = math.max(_largestDelivery, chunk.length);
    try {
      final bodies = _decoder.add(chunk);
      for (final body in bodies) {
        _acceptFrame(this, body);
      }
      _peakReadAhead = math.max(_peakReadAhead, _readAhead);
      _pauseIfFull(completedFrame: bodies.isNotEmpty);
    } on FrameDecodeException catch (error) {
      // The stream itself is intact; the worker is not trusted further.
      _invalid = error;
      _desync(error);
    } on FrameException catch (error) {
      _desync(error);
    }
    _wakeUp();
  }

  /// Pauses reading once the read-ahead is at the limit, but never inside the
  /// frame that was in flight when it got there: that frame completes
  /// first, and only the frames after it wait.
  void _pauseIfFull({required bool completedFrame}) {
    final subscription = _subscription;
    if (_readAhead < _bound || subscription == null || subscription.isPaused) {
      return;
    }
    if (_decoder.pendingBytes == 0 || (_finishingFrame && completedFrame)) {
      _finishingFrame = false;
      subscription.pause();
    } else {
      _finishingFrame = true;
    }
  }

  /// Reads again after a pause.
  void _resume() {
    _finishingFrame = false;
    final subscription = _subscription;
    if (subscription != null && subscription.isPaused) subscription.resume();
  }

  /// The next byte can no longer be trusted to start a frame.
  void _desync(Object error) {
    _error = error;
    _onDesync();
  }

  void _end() {
    _ended = true;
    if (!_closed.isCompleted) _closed.complete();
    if (_error == null) {
      try {
        _decoder.close();
      } on FrameException catch (error) {
        _error = error;
      }
    }
    _wakeUp();
  }

  void _fail(Object error) {
    _error ??= error;
    _end();
  }

  void _wakeUp() {
    _wake?.complete();
    _wake = null;
  }
}

void _checkTurn({
  required bool busy,
  required bool closed,
  required MontyCrashedError? crash,
}) {
  if (busy) {
    throw StateError('ProcessChannel.turn: a turn is already in flight');
  }
  if (crash != null) throw crash;
  if (closed) throw StateError('ProcessChannel.turn: channel is closed');
}

Future<Process> _startProcess(String path, List<String> args) => Process.start(
  path,
  args,
  environment: workerEnvironment(
    isWindows: Platform.isWindows,
    parent: Platform.environment,
  ),
  includeParentEnvironment: false,
);

Future<void> _closeBounded(ProcessChannel channel, Duration timeout) async {
  final deadline = Completer<void>();
  final timer = Timer(timeout, () {
    channel.kill();
    deadline.complete();
  });
  try {
    final cleanup = channel._close(deadline.future)..ignore();
    await Future.any<void>([cleanup, deadline.future]);
  } finally {
    timer.cancel();
  }
}

void _killProcess(ProcessChannel channel) {
  if (channel._stopRequested || channel._exited) return;
  channel._stopRequested = true;
  channel._process.kill(ProcessSignal.sigkill);
}

Future<int> _exitWithin(ProcessChannel channel, Duration grace) =>
    channel._process.exitCode.timeout(
      grace,
      onTimeout: () {
        _killProcess(channel);

        return channel._process.exitCode;
      },
    );

Future<void> _shutdown(ProcessChannel channel) async {
  try {
    final frame = Frame.encode(pb.ParentRequest(shutdown: pb.Shutdown()));
    final input = channel._process.stdin..add(frame);
    await input.close();
    recordFrame(channel.recorder, frame.length, 'sent');
  } on Object {
    // Process exit confirms release after a failed shutdown write.
  }
  await channel.resourceRelease;
}

/// Completes when [future] completes, discarding its value.
Future<void> _settled(Future<Object?> future) async {
  await future;
}

Future<void> _joinProcessCleanup(ProcessChannel channel) async {
  await Future.wait([
    channel._stderrDrain ??= channel._stderr.drain(
      ProcessChannel.pipeDrainGrace,
    ),
    _stdoutCleanup(channel._events),
    ?channel._reap,
    ?channel._sendCleanup,
  ]);
}

Future<void> _stdoutCleanup(EventQueue events) async {
  await events._closed.future;
  await events._cancelling;
}

Future<pb.ChildEvent?> _nextRecordedFrame(ProcessChannel channel) =>
    inRecordingScope(channel.recorder, channel._events.next);

void _acceptFrame(EventQueue queue, Uint8List body) {
  final size = Frame.prefixLength + body.length;
  final event = FrameScan.decodeChildEvent(body);
  if (event.whichKind() == pb.ChildEvent_Kind.ping) {
    queue._onPing?.call(size);

    return;
  }
  queue._queue.add((event, size));
  queue._readAhead += size;
  queue._largestFrame = math.max(queue._largestFrame, size);
}

/// Replies to a `Ping` liveness probe with a write-only `Pong` frame
/// (`monty.proto:1179`, `src/worker.rs:298`): opens no turn and expects no
/// reply.
void _sendPong(ProcessChannel channel, int pingBytes) {
  channel._recordingZone.run(() {
    recordFrame(channel.recorder, pingBytes, 'received');
    if (!channel.isAlive) return;
    final frame = Frame.encode(pb.ParentRequest(pong: pb.Pong()));
    if (_added(channel._process.stdin, frame)) {
      recordFrame(channel.recorder, frame.length, 'sent');
    }
  });
}
