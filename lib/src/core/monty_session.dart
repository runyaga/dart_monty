/// One session per checkout: a Python session on a worker the pool has
/// dedicated to it, driven through its single [WorkerLease].
///
/// [MontySession] is exported. The rest is internal to the package.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:dart_monty/src/core/host_answers.dart';
import 'package:dart_monty/src/core/host_bindings.dart';
import 'package:dart_monty/src/core/mount/mount_dir.dart';
import 'package:dart_monty/src/core/proto_session.dart'
    as proto
    show FeedOptions;
import 'package:dart_monty/src/core/proto_session.dart' hide FeedOptions;
import 'package:dart_monty/src/core/resource_limits.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/arena_nodes.dart';
import 'package:dart_monty/src/protocol/arena_reader.dart'
    show ArenaReader, HostObjectLookup;
import 'package:dart_monty/src/protocol/arena_writer.dart';
import 'package:dart_monty/src/protocol/frame.dart';
import 'package:dart_monty/src/protocol/frame_scan.dart' show cutSourceFilename;
import 'package:dart_monty/src/protocol/interpreter_close_receipt.dart';
import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/protocol/monty_snapshot.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/raised_record.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:dart_monty/src/transport/default_print.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';
import 'package:fixnum/fixnum.dart';

part 'feed_drive.dart';
part 'hold.dart';
part 'session_close.dart';
part 'session_channel.dart';

/// Kills the worker of a session collected without [MontySession.close] and
/// frees its slot (q2). Its token is the session's lease, not the session,
/// so it takes the lease's one exactly-once release. Best effort: a
/// finalizer may never run, so a session must still be closed.
final Finalizer<WorkerLease> _dropped = Finalizer((lease) => lease.kill());

final class _LeasedSession implements MontySession {
  _LeasedSession(this._hold, this._channel, this._proto, this._config) {
    _channel.onSuspended = _handOff;
    // A live snapshot holds its drive, and so this session: a suspended
    // run is never collected.
    _dropped.attach(this, _hold.lease, detach: _hold);
  }

  final _Hold _hold;
  final _SessionChannel _channel;
  final ProtoSession _proto;
  final SessionConfig _config;
  _SessionClose? _closing;

  /// The feed or resume running now, if any.
  Future<Object?>? _active;

  /// Fails the running call if close interrupts a host callback.
  void Function()? _failTurn;

  /// The running `feedRun`'s host side, whose sleeps a close ends.
  HostAnswers? _feedHost;

  /// The latest `feedStart`'s drive, whose sleeps a close ends.
  _FeedDrive? _snapshots;

  /// Feeds waiting for the turn, oldest first (upstream's turn lock is
  /// first come, first served).
  final Queue<Completer<void>> _waiters = Queue();

  /// Whether the oldest waiter was just handed the turn and has not yet
  /// taken it: a new feed must queue behind it.
  bool _reserved = false;

  @override
  int? get workerPid =>
      _hold.isFinished || _channel.inTurn ? null : _hold.lease.pid;

  @override
  Future<MontyValue> feedRun(
    String code, {
    Map<String, MontyValue> inputs = const {},
    Map<String, MontyValue> externalLookup = const {},
    PrintCallback? printCallback,
    List<MountDir> mount = const [],
    String? cwd,
    OsHandler? os,
    bool skipTypeCheck = false,
  }) => Future.sync(() {
    _admitSessionMountFeed(_channel, mount);
    checkCwdText(cwd);
    _hold.used = true;

    return _withTurn(
      () {
        final request = _proto.prepareFeed(
          code,
          inputs,
          cwd: cwd,
          firstMount: mount.firstOrNull?.virtualPath,
          skipTypeCheck: skipTypeCheck,
        );

        return _drive(
          request,
          host: _hostFor(
            this,
            _config,
            externalLookup,
            os,
            mount,
          ),
          printCallback: printCallback,
        );
      },
      feed: true,
    );
  });

  @override
  Future<MontySnapshot> feedStart(
    String code, {
    Map<String, MontyValue> inputs = const {},
    Map<String, MontyValue> externalLookup = const {},
    PrintCallback? printCallback,
    List<MountDir> mount = const [],
    String? cwd,
    OsHandler? os,
    bool skipTypeCheck = false,
  }) => Future.sync(() {
    _admitSessionMountFeed(_channel, mount);
    checkCwdText(cwd);
    _hold.used = true;

    return _withTurn(
      () {
        final request = _proto.prepareFeed(
          code,
          inputs,
          cwd: cwd,
          firstMount: mount.firstOrNull?.virtualPath,
          skipTypeCheck: skipTypeCheck,
        );
        final drive = _newDrive(
          this,
          externalLookup,
          printCallback,
          os,
          mount,
        );

        return drive.step(request);
      },
      feed: true,
    );
  });

  @override
  Future<void> loadSession(Uint8List state) async {
    _hold.claimFresh();
    final (event, _) = await _withTurn(() => _proto.load(state), feed: false);
    if (event != null) {
      // A worker restored to the wrong kind of dump cannot be trusted: the
      // session ends, as upstream discards it.
      _hold.lease.kill(reason: 'discarded', outcome: 'error');
      throw recordError(
        const RaisedRecord(
          'RuntimeError',
          'this dump is a suspended snapshot — use load_snapshot() to '
              'resume it',
          [],
        ),
      );
    }
  }

  @override
  Future<MontySnapshot> loadSnapshot(
    Uint8List state, {
    List<MountDir> mount = const [],
    Map<String, MontyValue> externalLookup = const {},
    PrintCallback? printCallback,
    OsHandler? os,
  }) => _withTurn(() {
    _admitSessionMountFeed(_channel, mount);
    final host = _hostFor(this, _config, externalLookup, os, mount);
    try {
      _hold.claimFresh();
    } on Object {
      host.dispose();
      rethrow;
    }
    final drive = _FeedDrive(
      this,
      host,
      printCallback ?? _platformPrint,
    );
    _snapshots = drive;

    return drive.restore(state);
  }, feed: false);

  @override
  Future<Uint8List> dump() async {
    _refuseInPrint(this);
    if (_hold.isFinished) throw _finishedError();

    // The channel holds it until any turn in flight is over.
    return _proto.dump();
  }

  @override
  Future<void> installDependencies(List<String> requirements) =>
      Future.sync(() {
        // Read when called, as the binding reads its argument: the list the
        // caller holds may change before the turn is free.
        final taken = [...requirements];
        checkRequirementsText(taken);

        // Refused as a feed is while a suspension waits, in its own words.
        return _withTurn(
          () async {
            // A dump runs outside the turns, on the channel: wait for it, as
            // upstream's checkout lock does, and look again.
            if (_channel.inTurn) {
              while (_channel.inTurn) {
                await _channel.turnOver;
              }
              if (_hold.isFinished) throw _finishedError();
            }
            // Installing nothing trivially succeeds, the sandbox worker too.
            if (taken.isEmpty) return;
            checkRequirements(taken);
            await _proto.installDependencies(taken);
          },
          feed: true,
          pending: _pendingInstallError,
        );
      });

  @override
  Future<void> close() {
    final state = _closeState..start(_close);

    return state.safe.future;
  }

  @override
  Future<void> get safeCleanup => _closeState.safe.future;

  @override
  Future<void> get resourceRelease => _closeState.release;

  @override
  Future<InterpreterCloseReceipt> closeBounded(Duration remaining) {
    final state = _closeState
      ..shorten(remaining)
      ..start(_close);

    return state.receipt.future;
  }

  /// Runs [body] holding the turn, after any running drive or resume and
  /// any feed queued before it. A feed ([feed]) is refused while a
  /// suspension awaits an answer.
  Future<T> _withTurn<T>(
    Future<T> Function() body, {
    required bool feed,
    StateError Function() pending = _pendingError,
  }) async {
    _refuseInPrint(this);
    if (_hold.isFinished) throw _finishedError();
    // Null when the turn is free now: no await, so the body below starts
    // in this same synchronous step and no other call can slip in.
    final wait = _turnWait(feed: feed, pending: pending);
    if (wait != null) {
      await wait;
      // From here to the body's start is one synchronous step: the turn
      // stays reserved until this call holds it, so no new feed can slip
      // in between.
      _reserved = false;
      if (_hold.isFinished || _active != null || (feed && _suspended)) {
        // Woken by a close, or by the running feed suspending: this call
        // cannot run, and the next waiter learns the same.
        _handOff();
        _refused(finished: _hold.isFinished, pending: pending);
      }
    }
    // The call's own outcome: the body's, unless a close while a host
    // callback runs fails it first (the body then ends unwatched). It is in
    // place before the body starts, so host code that closes the session
    // before its first await fails it too.
    final outcome = _turnOutcome<T>(this);
    _active = outcome.future;
    // A body that throws before its first await (an input the writer
    // refuses) still releases the turn below.
    unawaited(_settle(outcome, Future.sync(body)));
    try {
      return await outcome.future;
    } finally {
      _active = null;
      _failTurn = null;
      _handOff();
    }
  }

  Future<MontyValue> _drive(
    pb.ParentRequest request, {
    required HostAnswers host,
    required PrintCallback? printCallback,
  }) async {
    _feedHost = host;
    try {
      // A dead worker is mapped and its slot freed by the session channel,
      // at the transport. A MontyCrashedError that reaches here unmapped was
      // thrown by a host callback, or by the driver after it killed the
      // worker; either passes through as is.
      final result = await _proto.drive(
        request,
        host,
        onPrint: _leasedPrint(
          this,
          _printingIn(this, printCallback ?? _platformPrint),
        ),
        options: proto.FeedOptions(
          collectPrints: false,
          abandoned: () => _hold.isFinished,
        ),
      );

      return result.value;
    } finally {
      // Also covers rejection before ProtoSession enters its drive loop.
      host.dispose();
      if (identical(_feedHost, host)) _feedHost = null;
    }
  }
}

extension on _LeasedSession {
  /// What this call must wait on to hold the turn, or null when the turn
  /// is free now.
  ///
  /// With nobody ahead and the worker suspended (on a host call, or on an
  /// answer that was too large to send), upstream's turn lock is free and
  /// a [feed] would take it, then refuse: so it throws at once.
  Future<void>? _turnWait({
    required bool feed,
    required StateError Function() pending,
  }) {
    final queueFree = _waiters.isEmpty && !_reserved;
    if (feed && queueFree && _suspended) throw pending();

    if (_active == null && queueFree) return null;
    // Queued, to be handed the turn.
    final turn = Completer<void>();
    _waiters.add(turn);

    return turn.future;
  }

  /// Whether the worker waits for an answer to a suspension: the running
  /// feed's host call, or an answer that was refused as too large to send,
  /// which leaves the suspension pending after its feed failed.
  ///
  /// A dump in flight leaves it so while no call's turn waits behind it: a
  /// feed made from host code meanwhile is refused at once, rather than
  /// queued behind the call that suspended. Behind a waiting turn (a
  /// resume) the feed queues, to be checked once that call is over, as
  /// upstream checks under its lock.
  bool get _suspended =>
      _channel.pendingSuspension &&
      (!_channel.inTurn || (_channel.dumping && _channel.waitingCalls == 0));

  /// Hands the turn to the oldest waiting feed, which then starts, or
  /// fails and hands it on.
  void _handOff() {
    if (_waiters.isEmpty) return;
    _reserved = true;
    _waiters.removeFirst().complete();
  }
}

/// Checks mounts against the session's selected backend.
void _admitSessionMountFeed(_SessionChannel channel, List<MountDir> mount) =>
    runZoned(
      () => admitMountFeed(mount),
      zoneValues: {
        #sessionMountTransport: switch (channel._options.backend) {
          MontyBackend.ffi => 'ffi',
          MontyBackend.ffiWasm => 'ffiWasm',
          MontyBackend.process => 'process',
          MontyBackend.browser => 'web-worker',
          MontyBackend.platformDefault => null,
        },
      },
    );

/// The drive of a started feed, recorded as the session's latest snapshots.
_FeedDrive _newDrive(
  _LeasedSession session,
  Map<String, MontyValue> externalLookup,
  PrintCallback? printCallback,
  OsHandler? os,
  List<MountDir> mount,
) => session._snapshots = _FeedDrive(
  session,
  _hostFor(session, session._config, externalLookup, os, mount),
  printCallback ?? _platformPrint,
);

/// The host side of one feed of a session with [config]: [externalLookup]
/// and [os], and system sleeps waited up to the session's maximum.
HostAnswers _hostFor(
  _LeasedSession session,
  SessionConfig config,
  Map<String, MontyValue> externalLookup,
  OsHandler? os,
  List<MountDir> mount,
) {
  final host = HostAnswers(
    externalLookup: session._proto.bindings.lookup(externalLookup),
    modules: session._proto.modules,
    os: os,
    mount: mount,
    systemSleepMax: config.systemSleepMax,
    objects: session._proto.objects,
    recorder: session._proto.recorder,
    callbackScope: <R>(R Function() body) =>
        runHostCallback(session._hold.lease, body),
  );
  return _checkMountedHost(host, session._proto.bindings, mount);
}

HostAnswers _checkMountedHost(
  HostAnswers host,
  FrozenHostBindings bindings,
  List<MountDir> mount,
) {
  try {
    host.checkMountedStubs(bindings.stubModules, mount, (source, uri, module) {
      bindings.checkStubs(source, uri: uri, module: module);
    });
    return host;
  } on Object {
    host.dispose();
    rethrow;
  }
}

/// Throws what a call refused its turn learns: the session is finished,
/// or a suspension waits ([pending] words it).
Never _refused({
  required bool finished,
  required StateError Function() pending,
}) => throw finished ? _finishedError() : pending();

StateError _pendingInstallError() => StateError(
  'install_dependencies called while a suspension is awaiting an answer',
);

/// A Python session on a worker dedicated to it until [close].
///
/// One call owns the protocol turn at a time, and other calls queue in arrival
/// order. A suspended feed owns no turn. Its suspension wakes queued feeds,
/// which then fail with [StateError], and a newly arriving feed fails
/// immediately. Calls from the session's own print callback also fail
/// immediately because that callback runs inside the turn, except [close],
/// which succeeds and terminates the worker.
///
/// Python runtime and syntax errors leave the session usable. A dead worker,
/// timeout, duration backstop, or protocol violation throws
/// [MontyCrashedError] and finishes it. The interpreter's
/// [ResourceLimits.maxMemory] raises a sandbox `MemoryError` with traceback and
/// leaves the session usable.
/// A worker allocator failure exits with code 65 and raises `MemoryError`
/// without traceback with the message `the worker exceeded its memory limit
/// and was terminated`. The session then finishes.
///
/// Inputs bind as globals before code runs and take precedence over
/// `externalLookup`. A plain lookup value converts and binds on first read, so
/// later feeds reuse it without another lookup. A host function binds on read
/// and runs outside the protocol turn. Under [feedStart], its lookup and call
/// are separate suspensions in that order. A lookup value that cannot convert
/// finishes the session and propagates its conversion error to Dart.
/// Python conversion refusals raise [MontyRuntimeError]. Values that Python
/// cannot represent, such as an unknown exception type, raise [ArgumentError].
/// A host function uses its lookup key as its name and keeps its docstring. A
/// call to another lookup value raises `TypeError`, and an absent name raises
/// `NameError`.
///
/// The working directory persists across feeds, including changes from
/// `os.chdir`. Before establishment, it uses the first mount's virtual path or
/// `/`. The first feed that reaches the worker establishes it, as upstream
/// 1.2.0 does: from then on the session names no directory, and the worker
/// keeps the one it has. A feed the type check rejects keeps the directory it
/// was given, because the worker adopts the directory before it type-checks
/// the snippet. A feed the source-nesting check refuses leaves the directory
/// as it was, because the worker answers that refusal before it adopts the
/// directory. A syntax error, runtime error, or successful restore
/// establishes it too. A relative path or NUL raises a recoverable
/// `ValueError` before code or mounts run. An unpaired surrogate throws
/// [ArgumentError].
///
/// This sample uses `example/core/02_stateful.dart`.
///
/// ```dart
/// await Monty.withPool((pool) => pool.withSession((session) async {
///   await session.feedRun('x = 10');
///   await session.feedRun('y = 20');
///   final result = await session.feedRun('x + y');
///   assert(result == const MontyInt(30));
/// }));
/// ```
abstract interface class MontySession implements _InterpreterClose {
  /// Runs one Python snippet to completion and returns its last expression.
  ///
  /// A throwing print callback receives no more text but lets the turn finish.
  /// A collector overflow remains `MemoryError`. An [ExternalException] selects
  /// its known Python type, and an unknown type or any other throw becomes
  /// `Exception` with its text. `SyntaxError`
  /// produces [MontySyntaxError], while other types produce
  /// [MontyRuntimeError]. None carries a traceback. The session remains usable
  /// after a completed or raised turn, but finishes when the turn ends
  /// suspended on a host call. A callback that never completes ends at the
  /// earliest turn deadline or at [close], which kills the worker.
  ///
  /// This method waits for `system.sleep` and `system.async_sleep`, capped by
  /// the OS policy at 10 seconds by default. [skipTypeCheck]
  /// bypasses the session's configured check for this snippet. A completed feed
  /// releases its mount table. A feed without a final expression returns
  /// [MontyNone]. The feed tries its mounts before [os], and mount
  /// overlay data and write budgets end with the feed. A closed native mount
  /// throws [StateError]. Closed source mounts and overlapping mounts throw
  /// [MontyRuntimeError]. Without [os], OS calls are declined.
  /// [printCallback] receives `stdout` or `stderr` in order, and each returned
  /// future completes before the next run is delivered. The default writes to
  /// native standard streams or the browser console. Inputs over 256 MiB throw
  /// [MontyRuntimeError] and leave the session usable. `system.async_sleep`
  /// waits through the futures protocol, so sibling tasks run while it waits.
  ///
  /// Sleeps, OS calls, name lookups and host calls suspend the session, so a
  /// concurrent [feedRun] on it fails with [StateError], as upstream does.
  // Divergence: C-2: Inputs require MontyValue instead of CPython objects because Dart has no Python object references (upstream crates/monty-python/src/pool.rs:312 at 1.5.0)
  Future<MontyValue> feedRun(
    String code, {
    Map<String, MontyValue> inputs = const {},
    Map<String, MontyValue> externalLookup = const {},
    PrintCallback? printCallback,
    List<MountDir> mount = const [],
    String? cwd,
    OsHandler? os,
    bool skipTypeCheck = false,
  });

  /// Starts one Python snippet and returns its first snapshot.
  ///
  /// The feed retains its mount table, lookup, OS handler, print callback, and
  /// working directory across resumes. [FunctionSnapshot.resumeAuto] forwards
  /// `system.sleep` and `system.async_sleep` to the mounts and OS handler.
  /// A manual resume sends its supplied answer directly. Every resume uses the
  /// same budgets, deadlines, and close behavior as a feed turn. Other
  /// parameter behavior follows [feedRun].
  Future<MontySnapshot> feedStart(
    String code, {
    Map<String, MontyValue> inputs = const {},
    Map<String, MontyValue> externalLookup = const {},
    PrintCallback? printCallback,
    List<MountDir> mount = const [],
    String? cwd,
    OsHandler? os,
    bool skipTypeCheck = false,
  });

  /// Restores a between-feed dump into a fresh session.
  ///
  /// The dump replaces globals, script name, type-check settings, and working
  /// directory. The feed and turn durations are bounded by the destination's
  /// ceilings, which a dump may only tighten.
  /// A used session throws [StateError]. A mid-feed dump throws
  /// [MontyRuntimeError] and finishes the session. Corrupt bytes throw
  /// [MontyRuntimeError] and leave a fresh session usable. Dump bytes are
  /// trusted and must come unchanged from a compatible producer.
  Future<void> loadSession(Uint8List state);

  /// Restores a mid-feed dump into a fresh session.
  ///
  /// A between-feed dump throws [MontyRuntimeError] and finishes the session.
  /// Dumps contain no mounts, overlay state, host-object registrations, or host
  /// coroutines. Callers must supply mounts and re-register named host objects.
  /// An unregistered object identifier decodes to a proxy whose method call
  /// raises `RuntimeError`. A restored [FutureSnapshot] must use manual
  /// [FutureSnapshot.resume] because automatic resume has no original
  /// coroutines. The same fresh-session, budget, corruption, and trust rules
  /// as [loadSession] apply. The re-announced suspension counts against the
  /// receiving suspension budget, so a zero ceiling aborts this load with
  /// `RuntimeError`.
  Future<MontySnapshot> loadSnapshot(
    Uint8List state, {
    List<MountDir> mount = const [],
    Map<String, MontyValue> externalLookup = const {},
    PrintCallback? printCallback,
    OsHandler? os,
  });

  /// The session, idle or suspended, as opaque bytes that [loadSession] or
  /// [loadSnapshot] restores, in this worker or another (upstream's
  /// `dump`). The session runs on as it was.
  ///
  /// It runs between protocol turns, so a host function may dump its own
  /// session while its call waits. From inside a print callback it throws
  /// [StateError]. An error the worker reports instead (a dump too large to
  /// send) is thrown as [MontyRuntimeError], and the session is unchanged.
  Future<Uint8List> dump();

  /// Installs [requirements], PEP 508 strings, for the session's later feeds
  /// (upstream's `install_dependencies`).
  ///
  /// An empty list succeeds. Core's worker is the pure-Monty sandbox, which
  /// has no host interpreter to install for, so any other list throws
  /// [MontyRuntimeError] (`RuntimeError`: "dependency installation is only
  /// supported by the CPython worker") and the session runs on. Each
  /// requirement is checked first, in order, as upstream's pool checks it: a
  /// blank one, or one starting with `-` after trimming (uv would read an
  /// option), throws [MontyRuntimeError] (`ValueError`) with upstream's
  /// text. One with an unpaired surrogate throws [ArgumentError]
  /// (upstream's `UnicodeEncodeError`) before any is checked.
  ///
  /// While a suspension is unanswered it throws [StateError]
  /// ("install_dependencies called while a suspension is awaiting an
  /// answer"). A finished session throws [StateError] too.
  Future<void> installDependencies(List<String> requirements);

  /// The worker's process id. Null on the web and in-process transports, once
  /// the session is finished, and while a protocol turn is in flight.
  int? get workerPid;

  /// Ends the session and releases its pool slot.
  ///
  /// With no protocol turn in flight, including while host code runs, this
  /// sends Reset and waits up to the pool request timeout. A null timeout waits
  /// as long as the worker takes. The pool kills the worker without Reset
  /// when it is closed and no checkout is waiting. Host code continues, but
  /// its late result is discarded.
  ///
  /// During a protocol turn, including a host-initiated [dump], this kills the
  /// worker without Reset and fails the turn with [MontyCrashedError] with the
  /// message `monty worker killed: the session was closed during a turn`. A
  /// call that awaits a host callback fails as finished at once, while the
  /// callback continues and its late result is discarded. This method never
  /// throws and is idempotent. A finalizer kills an abandoned session only as
  /// a fallback and may never run.
  Future<void> close();
}

/// Configures a session on [lease]'s worker. On failure the worker is
/// killed and its slot freed before the error is rethrown.
Future<MontySession> openPoolSession(
  WorkerLease lease,
  PoolOptions options,
  SessionConfig config,
) async {
  final hold = _Hold(lease);
  final channel = _SessionChannel(hold, options, config);
  try {
    return _LeasedSession(
      hold,
      channel,
      await ProtoSession.open(channel, config),
      config,
    );
    // A dead worker was mapped by the channel; any failure frees the slot.
  } on Object {
    lease.kill(reason: 'discarded', outcome: 'error');
    rethrow;
  }
}

StateError _finishedError() => StateError('the session is finished');

/// The zone key under which print callbacks record the sessions whose
/// turns they run inside: every enclosing one, so nesting keeps them all.
final Object _printZone = Object();

final class _PrintZone {
  const _PrintZone(this.sessions);

  final Set<_LeasedSession> sessions;
}

Set<_LeasedSession> _printingSessions() => switch (Zone.current[_printZone]) {
  _PrintZone(:final sessions) => sessions,
  _ => const {},
};

bool _inPrintCallback(_LeasedSession session) =>
    _printingSessions().contains(session);

/// Throws [StateError] inside one of [session]'s print callbacks: they run
/// inside the turn, so a call back into it would wait on itself.
void _refuseInPrint(_LeasedSession session) {
  if (_inPrintCallback(session)) {
    throw StateError(
      'a print callback cannot call its own session: it runs inside the '
      'turn',
    );
  }
}

/// [print] marked as [session]'s, so a call back into that session from
/// inside it is refused rather than left waiting on the turn it is part of.
PrintCallback _printingIn(_LeasedSession session, PrintCallback print) =>
    (stream, text) => runZoned(
      () => print(stream, text),
      zoneValues: {
        _printZone: _PrintZone({..._printingSessions(), session}),
      },
    );

/// [print] run as a host callback of [session]'s lease, so a checkout it
/// awaits from its own full pool is refused rather than left waiting.
PrintCallback _leasedPrint(
  _LeasedSession session,
  PrintCallback print,
) =>
    (stream, text) =>
        runHostCallback(session._hold.lease, () => print(stream, text));

/// The platform's own print sink, for a session the caller gave no print
/// callback to.
///
/// The call to the platform's factory lives in this file, because a part
/// file's call sites are not references the unused-code check counts.
FutureOr<void> _platformPrint(String stream, String text) =>
    platformDefaultPrint().write(stream, text);

StateError _pendingError() =>
    StateError('feed called while a suspension is awaiting an answer');

/// The suspension and sleep budgets of one checkout: the limits in force
/// and what the session has used of them.
///
/// The count is per checkout, not per feed: every turn-ending event goes
/// through [admit], which counts a suspension, charges a system sleep, and
/// says when the feed must be aborted instead. A worker reply can only
/// tighten a limit.
///
/// It also holds the feed and turn duration budgets the parent backstops.
/// A reply can only tighten either: ordinary replies echo the session's, a
/// `Load` reply reports the dump's, and the tighter of the two is kept
/// (upstream's `tighter`). A reply that reports no duration leaves the
/// budget in force as it is.
///
/// The reported feed execution belongs to this budget too: it is monotonic
/// within one feed, resets when the next feed starts, and a load saves or
/// replaces it along with the rest of the budget.
///
/// Loading a dump follows upstream (`checkout.rs` `begin_load`, `forget`,
/// `end_load`): [beginLoad] keeps the two limits as ceilings and restarts
/// both counts, and keeps the two duration budgets as the ceilings the
/// dump's may tighten (upstream's `forget`). The `Load` reply, when it is
/// `Ok` or a suspension, tightens those ceilings with the dump's own, and a
/// re-announced suspension is counted and charged again as it arrives. Any
/// other reply, or none ([endLoad]), puts the budget back as it was before
/// the load, and a reply that tightens it does so on the restored budget.
// session_budget_test.dart names SessionBudget in _budget and _state.
// ignore: unnecessarily-public-code
final class SessionBudget {
  /// A fresh budget for [config]: its limits, nothing used.
  // session_budget_test.dart constructs SessionBudget in _budget.
  // ignore: unnecessarily-public-code
  SessionBudget(SessionConfig config)
    : _feedBudget = config.limits?.maxFeedDuration,
      _turnBudget = config.limits?.maxTurnDuration,
      _suspensionLimit = config.limits?.maxSuspensions ?? defaultMaxSuspensions,
      _sleepLimit = switch (config.limits?.maxTotalSleep) {
        final limit? => nanosOf(limit),
        null => null,
      },
      _systemSleepCap = config.systemSleepCapNanos;

  /// The feed's duration budget, which the parent backstops: the session's
  /// `maxFeedDuration`, tightened by a reply that reported a smaller one. Null
  /// while there is none.
  // session_budget_test.dart reads feedBudget in budgets and ceilings.
  // ignore: unnecessarily-public-code
  Duration? get feedBudget => _feedBudget;
  Duration? _feedBudget;

  /// Each execution turn's duration budget, which the parent backstops:
  /// the session's `maxTurnDuration`, tightened by a reply that reported a
  /// smaller one. Null while there is none.
  // session_budget_test.dart reads turnBudget in budgets and ceilings.
  // ignore: unnecessarily-public-code
  Duration? get turnBudget => _turnBudget;
  Duration? _turnBudget;

  /// The feed execution the worker most recently reported, without allowing
  /// a later reply in the same feed to lower the parent's backstop.
  // session_budget_test.dart reads reportedFeedExecution for feeds and loads.
  // ignore: unnecessarily-public-code
  Duration get reportedFeedExecution => _reportedFeedExecution;
  Duration _reportedFeedExecution = Duration.zero;

  /// How many suspensions the session may make before the next one aborts
  /// its feed: `maxSuspensions`, or a smaller limit a reply reported.
  // session_budget_test.dart reads suspensionLimit in _state and limits.
  // ignore: unnecessarily-public-code
  int get suspensionLimit => _suspensionLimit;
  int _suspensionLimit;

  /// The most the session's system sleeps may add up to, in nanoseconds as
  /// upstream's `Duration`: `maxTotalSleep`, or a smaller limit a reply
  /// reported. Null while there is none.
  // session_budget_test.dart reads sleepLimit in _state and limits.
  // ignore: unnecessarily-public-code
  BigInt? get sleepLimit => _sleepLimit;
  BigInt? _sleepLimit;

  /// Suspensions counted so far, the one that passed the limit included.
  // session_budget_test.dart reads suspensions in _state and counts.
  // ignore: unnecessarily-public-code
  int get suspensions => _suspensions;
  int _suspensions = 0;

  /// System sleep charged so far in nanoseconds, with each sleep capped.
  // session_budget_test.dart reads slept in _state and sleep-charge assertions.
  // ignore: unnecessarily-public-code
  BigInt get slept => _slept;
  BigInt _slept = BigInt.zero;

  /// The longest one system sleep is charged, in nanoseconds.
  final BigInt _systemSleepCap;

  /// The budget as it was before a load whose reply has not yet decided
  /// it (upstream's `pending_load_budget`).
  _Saved? _beforeLoad;

  /// Starts a feed: only a feed request may reset the worker-reported clock.
  // session_budget_test.dart calls beginFeed to check feed-clock reset.
  // ignore: unnecessarily-public-code
  void beginFeed() {
    _reportedFeedExecution = Duration.zero;
  }

  /// Starts loading a dump: the budget is saved, then both counts restart
  /// while both limits stay, as ceilings on the dump's, and the feed clock
  /// is forgotten. The two duration budgets stay as they are, as the ceilings
  /// the dump's may tighten (upstream's `begin_load` and `forget`).
  // session_budget_test.dart calls beginLoad to check saved and reset budgets.
  // ignore: unnecessarily-public-code
  void beginLoad() {
    _beforeLoad = (
      feed: _feedBudget,
      turn: _turnBudget,
      reportedFeedExecution: _reportedFeedExecution,
      suspensionLimit: _suspensionLimit,
      sleepLimit: _sleepLimit,
      suspensions: _suspensions,
      slept: _slept,
    );
    _reportedFeedExecution = Duration.zero;
    _suspensions = 0;
    _slept = BigInt.zero;
  }

  /// Ends a load: if no reply decided it (the request was refused before it
  /// was sent, or the worker died first), the budget saved by [beginLoad]
  /// comes back (upstream's `end_load`).
  // session_budget_test.dart calls endLoad to check budget restoration.
  // ignore: unnecessarily-public-code
  void endLoad() {
    if (_beforeLoad case final saved?) _restore(saved);
    _beforeLoad = null;
  }

  /// Records the turn-ending [event] (upstream's `update_from`, then its
  /// checks): records feed execution, adopts any smaller limit it reports,
  /// counts it if it is a suspension and charges it if it is a system sleep.
  ///
  /// Returns the exception to abort the feed with in its place, or null: a
  /// suspension past [suspensionLimit] is a `RuntimeError`. A system sleep
  /// that would pass [sleepLimit] is a `TimeoutError` and is not charged.
  ///
  /// The first event after [beginLoad] settles the load: `Ok` or a
  /// suspension adopts the dump. Anything else restores the budget saved
  /// before the load, then is recorded on it.
  // session_budget_test.dart calls admit through _admit for abort decisions.
  // ignore: unnecessarily-public-code
  pb.RaisedException? admit(pb.ChildEvent event) {
    if (_beforeLoad case final saved?) {
      _beforeLoad = null;
      if (event.whichKind() != pb.ChildEvent_Kind.ok && !isSuspension(event)) {
        _restore(saved);
      }
    }
    final reported = _durationOfMicros(event.feedExecutionMicros);
    if (reported > _reportedFeedExecution) {
      _reportedFeedExecution = reported;
    }
    _adoptLimits(event);
    if (!isSuspension(event)) return null;
    final limit = _suspensionLimit;
    if (++_suspensions > limit) {
      return _raised('RuntimeError', 'suspension limit $limit exceeded');
    }

    return _chargeSleep(event);
  }

  void _restore(_Saved saved) {
    _feedBudget = saved.feed;
    _turnBudget = saved.turn;
    _reportedFeedExecution = saved.reportedFeedExecution;
    _suspensionLimit = saved.suspensionLimit;
    _sleepLimit = saved.sleepLimit;
    _suspensions = saved.suspensions;
    _slept = saved.slept;
  }

  /// Tightens either duration budget to the one [event] reports, if smaller,
  /// and keeps the budget in force where [event] reports none (upstream's
  /// `update_from` and its `tighter`). A report of zero tightens the budget
  /// to nothing. The limits arrive as u64s and are compared exactly,
  /// unsigned: a dart2js `int` may hold a limit of 2^63 or more, which
  /// `Int64` would read as negative.
  void _adoptLimits(pb.ChildEvent event) {
    if (event.hasMaxFeedDurationMicros()) {
      _feedBudget = _tighter(_feedBudget, event.maxFeedDurationMicros);
    }
    if (event.hasMaxTurnDurationMicros()) {
      _turnBudget = _tighter(_turnBudget, event.maxTurnDurationMicros);
    }
    if (event.hasMaxTotalSleepMicros()) {
      final reported =
          BigInt.parse(event.maxTotalSleepMicros.toStringUnsigned()) *
          BigInt.from(1000);
      final current = _sleepLimit;
      if (current == null || reported < current) _sleepLimit = reported;
    }
    if (event.hasMaxSuspensions()) {
      final reported = BigInt.parse(event.maxSuspensions.toStringUnsigned());
      if (reported < BigInt.from(_suspensionLimit)) {
        _suspensionLimit = reported.toInt();
      }
    }
  }

  /// Charges [event], if it is a system sleep, against the sleep budget
  /// (upstream's `charge_sleep`): the delay as the session will wait it, cut
  /// to the system-sleep maximum, a delay that is not a valid duration
  /// counting as that maximum. A sleep that would pass the budget is not
  /// charged. The exception to abort the feed with is returned instead.
  pb.RaisedException? _chargeSleep(pb.ChildEvent event) {
    final seconds = _systemSleepSeconds(event);
    if (seconds == null) return null;
    final cap = _systemSleepCap;
    final requested = nanosFromSeconds(seconds) ?? cap;
    final delay = requested < cap ? requested : cap;
    final sum = _slept + delay;
    // Saturating, as Rust's Duration::saturating_add.
    final total = sum > durationMaxNanos ? durationMaxNanos : sum;
    final limit = _sleepLimit;
    if (limit != null && total > limit) {
      return _raised(
        'TimeoutError',
        'sleep limit exceeded: ${rustDurationNanos(total)} > '
            '${rustDurationNanos(limit)}',
      );
    }
    _slept = total;

    return null;
  }
}

/// A [SessionBudget] as [SessionBudget.beginLoad] saves it.
typedef _Saved = ({
  Duration? feed,
  Duration? turn,
  Duration reportedFeedExecution,
  int suspensionLimit,
  BigInt? sleepLimit,
  int suspensions,
  BigInt slept,
});

/// The most microseconds a reported duration budget is taken as: 2^53 - 1,
/// which every backend's `int` holds exactly, about 285 years. Upstream's
/// u64 range exceeds this bound.
const int _maxBudgetMicros = 0x1fffffffffffff;

/// [micros], a u64, as a [Duration], saturating at [_maxBudgetMicros].
Duration _durationOfMicros(Int64 micros) {
  final value = BigInt.parse(micros.toStringUnsigned());

  return Duration(
    microseconds: value > BigInt.from(_maxBudgetMicros)
        ? _maxBudgetMicros
        : value.toInt(),
  );
}

/// The tighter of the duration budget in force, [current], and the one
/// [reportedMicros] reports, which is present: the report is converted as
/// [_durationOfMicros] converts it, and the smaller of the two wins. A
/// [current] of null adopts the report (upstream's `tighter`).
Duration _tighter(Duration? current, Int64 reportedMicros) {
  final reported = _durationOfMicros(reportedMicros);
  if (current == null) return reported;

  return reported < current ? reported : current;
}

/// The delay of [event]'s system sleep, `time.sleep` or `asyncio.sleep`
/// (upstream charges both). Null for any other event.
double? _systemSleepSeconds(pb.ChildEvent event) {
  if (event.whichKind() != pb.ChildEvent_Kind.osCall) return null;
  final call = event.osCall;

  return switch (call.whichCall()) {
    pb.OsCall_Call.systemSleep => call.systemSleep.seconds,
    pb.OsCall_Call.asyncSystemSleep => call.asyncSystemSleep.delay,
    _ => null,
  };
}

/// The exception a feed is aborted with.
pb.RaisedException _raised(String type, String message) =>
    pb.RaisedException(excType: type, message: message);

/// Completes [done] with [work]'s outcome, unless it already ended. A
/// later outcome is dropped.
Future<void> _settle<T>(Completer<T> done, Future<T> work) async {
  try {
    final event = await work;
    if (done.isCompleted) return;
    done.complete(event);
  } on Object catch (error, stack) {
    if (!done.isCompleted) done.completeError(error, stack);
  }
}
