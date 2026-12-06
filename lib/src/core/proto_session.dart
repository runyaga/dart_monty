/// The minimal driver: one Python session on one worker, over any
/// [MontyChannel].
///
/// Configure, feed (answering name lookups, external function calls and OS
/// calls until the snippet ends), reset and close. Pure Dart and identical on
/// every backend: only the channel underneath differs.
///
/// `dart_monty.dart` exports `PrintCallback`.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dart_monty/src/core/collect_streams.dart';
import 'package:dart_monty/src/core/host_answers.dart';
import 'package:dart_monty/src/core/host_bindings.dart';
import 'package:dart_monty/src/core/os_policy.dart';
import 'package:dart_monty/src/core/resource_limits.dart';
import 'package:dart_monty/src/protocol/arena_nodes.dart' show rustDebug;
import 'package:dart_monty/src/protocol/arena_reader.dart';
import 'package:dart_monty/src/protocol/arena_writer.dart';
import 'package:dart_monty/src/protocol/host_objects.dart';
import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_rules.dart'
    show surrogateEncodeError;
import 'package:dart_monty/src/protocol/raised_record.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';

export 'package:dart_monty/src/core/host_answers.dart'
    show OsHandler, ProtoExternalFunction, coroutine;

/// The monty-proto schema version this driver speaks: upstream's
/// `PROTOCOL_VERSION` at the pinned tag.
// worker_connection_test.dart asserts the negotiated protocol version.
// ignore: unnecessarily-public-code
const int protocolVersion = 8;

/// What the driver reports as its version in `Configure`. Informational
/// only. The worker never checks it.
const String _driverVersion = '1.6.0';

/// One Python session on one worker.
///
/// A Python exception in fed code throws [MontyRuntimeError] (or
/// [MontySyntaxError]) carrying the traceback, and the session stays usable.
/// A worker that answers against the protocol is killed, and the call
/// throws [MontyCrashedError] with upstream's `monty worker protocol error`
/// message.
/// A dead worker throws [MontyCrashedError], and the session is over: open a
/// new one on a new channel.
///
/// [close] must be called: it is what ends the worker.
final class ProtoSession {
  ProtoSession._(
    this._channel,
    this._config,
    this.modules,
    this.bindings,
    this.externalModules,
  ) : objects = bindings.objects {
    final bridge = telemetryBridge;
    final channel = _channel;
    if (bridge != null && channel is TelemetryChannel) {
      recorder = TelemetryRecorder(bridge, channel.telemetryPid);
      channel.recorder = recorder;
    }
  }

  /// Parent-side recorder, absent without instrumentation.
  TelemetryRecorder? recorder;

  /// The host objects sent into this session, by id: the registry its
  /// inputs, answers and results resolve through. A load empties it.
  final HostObjects objects;

  /// The session's host modules: the mapping the host gave and the factory
  /// results cached for it.
  ///
  /// One per session, so a factory's result is cached for the session and
  /// every feed and resume of it sees the same one.
  final HostModules modules;

  /// Frozen declarations and mutable defaults owned by this checkout.
  final FrozenHostBindings bindings;

  /// The session's host modules, by name. The raw map keeps invalid protocol
  /// entries representable; public callers use registrations.
  ///
  /// The map given in the session's configuration is kept as it is, and read
  /// live: an entry added, replaced or removed after the session opened is
  /// seen by the next import. A session without one owns an empty map of
  /// its own, which the host may fill.
  // proto_session_test.dart inspects and mutates the live module map.
  // ignore: unnecessarily-public-code
  final Map<String, Object?> externalModules;

  /// Whether the most recent feed turn error kept the session suspended
  /// (`ChildEvent.feed_suspended == true`).
  bool lastErrorSuspended = false;

  final MontyChannel _channel;
  final SessionConfig _config;
  bool _busy = false;

  /// Whether the worker's working directory has been established: a feed
  /// reached it, whatever its outcome. Until then, an omitted cwd chooses the
  /// first mount or [_defaultCwd]. Afterwards it sends none, keeping the
  /// worker's directory, `os.chdir` included. A feed the source-nesting check
  /// refuses leaves the worker's directory as it was: the worker answers
  /// that refusal before it adopts the directory.
  bool _cwdSet = false;

  /// Configures a session on a worker channel.
  ///
  /// Invalid settings throw [ArgumentError] before any frame is sent. A worker
  /// settings refusal throws [ArgumentError]. A runtime refusal becomes its
  /// [MontyError]. A dead worker or protocol violation
  /// becomes [MontyCrashedError]. A settings refusal keeps the worker reusable.
  /// Other configuration failures kill the worker.
  static Future<ProtoSession> open(
    MontyChannel channel, [
    // aot_worker.dart omits the session configuration.
    // ignore: unnecessary-optional-parameters
    SessionConfig config = const SessionConfig(),
  ]) async {
    config.validate();
    final bindings = FrozenHostBindings(config.hostBindings);
    final session = await _sessionWithModules(channel, config, bindings);
    await session._guard(session._configure);

    return session;
  }

  /// Runs [code] and completes with its value.
  ///
  /// [inputs] are bound as global names before the code runs. A host
  /// object's wrapper among them (a [MontyValue] too) registers in
  /// [objects].
  /// A name the code
  /// leaves undefined resolves through [externalLookup]: a call to a host
  /// function there runs it and answers with its value, or, for a function
  /// marked with [coroutine], settles it through the futures protocol
  /// ([HostAnswers]). [onOsCall] answers OS calls, which are
  /// declined without it. [onPrint] sees each run of printed text as it
  /// arrives, and its future is awaited before the next one. The result
  /// also lists them all, unless the feed options turn print collection
  /// off.
  ///
  /// A failing [onPrint] follows upstream's binding: later prints are not
  /// delivered, the turn is still read to its end, and then the failure is
  /// thrown in place of the turn's outcome. The session survives a turn that
  /// completed or raised. One that ended suspended kills the worker.
  ///
  /// [options] adjust the feed (see [FeedOptions]). A snippet a
  /// type-checking session's check rejects throws [MontyTypingError].
  // aot_worker.dart runs corpus feeds.
  // ignore: unnecessarily-public-code
  Future<FeedResult> feed(
    String code, {
    Map<String, MontyValue> inputs = const {},
    Map<String, MontyValue> externalLookup = const {},
    OsHandler? onOsCall,
    PrintCallback? onPrint,
    FeedOptions options = const FeedOptions(),
  }) => Future.sync(
    () => drive(
      prepareFeed(code, inputs),
      HostAnswers(
        externalLookup: bindings.lookup(externalLookup),
        modules: modules,
        os: onOsCall,
        objects: objects,
        recorder: recorder,
      ),
      onPrint: onPrint,
      options: options,
    ),
  );

  /// Runs a prepared [initial] feed, its suspensions answered by [host],
  /// which is disposed when the feed ends. [host] supplies the sleep policy.
  /// Preparing before constructing [host] checks inputs and cwd before
  /// acquiring the feed's mount table.
  ///
  /// A name lookup [host] cannot answer (a value the writer refuses) throws
  /// its error and kills the worker, as upstream discards the checkout.
  Future<FeedResult> drive(
    pb.ParentRequest initial,
    HostAnswers host, {
    // proto_session_test.dart drives module imports without print options.
    // ignore: unnecessary-optional-parameters
    PrintCallback? onPrint,
    // proto_session_test.dart drives module imports without print options.
    // ignore: unnecessary-optional-parameters
    FeedOptions options = const FeedOptions(),
  }) => _guard(() async {
    final sink = _PrintSink(
      onPrint,
      collect: options._collectPrints,
      abandoned: options._abandoned,
    );
    var request = initial;
    try {
      for (;;) {
        final event = _turnEnd(await _feedTurn(request, sink));
        if (event.whichKind() == pb.ChildEvent_Kind.complete) {
          final complete = event.complete;
          final value = _built(
            completeReader(complete),
            complete.value,
            _violation,
          );

          return FeedResult._(value, List.unmodifiable(sink.prints));
        }
        // A ResolveFutures with no coroutine started is out of step with
        // this driver (upstream discards the checkout).
        final answer = await _answer(host, event, _channel);
        request =
            answer ?? _violation('unexpected event: ${event.whichKind().name}');
      }
    } finally {
      host.dispose();
    }
  });

  /// Sends [request] as one turn and returns how it ended: `Complete` or a
  /// suspension. A Python exception throws as [feed]'s do. Prints go to
  /// [onPrint] as [feed]'s do. For step-by-step driving.
  Future<pb.ChildEvent> step(
    pb.ParentRequest request, {
    // proto_session_test.dart runs raw cwd steps without callbacks.
    // ignore: unnecessary-nullable-parameters, unnecessary-optional-parameters
    PrintCallback? onPrint,
    // proto_session_test.dart runs raw cwd steps without callbacks.
    // ignore: unnecessary-nullable-parameters, unnecessary-optional-parameters
    bool Function()? abandoned,
  }) => _guard(() async {
    final sink = _PrintSink(onPrint, collect: false, abandoned: abandoned);

    return _turnEnd(await _feedTurn(request, sink));
  });

  /// A reader over the value [complete] carries, its structure checked and
  /// nothing built: an arena upstream rejects when the frame arrives is a
  /// protocol violation (upstream's "invalid payload from worker").
  ArenaReader completeReader(pb.Complete complete) {
    try {
      return ArenaReader(complete.values, hosts: objects.lookup)
        ..checkRoots([complete.value]);
    } on FormatException catch (e) {
      _violation('invalid payload from worker: ${e.message}');
    }
  }

  /// Drops all session state, then configures a fresh session on the same
  /// worker.
  // aot_worker.dart resets the session.
  // ignore: unnecessarily-public-code
  Future<void> reset() => _guard(() async {
    final event = await _channel.turn(pb.ParentRequest(reset: pb.Reset()));
    if (event.whichKind() != pb.ChildEvent_Kind.ok) _desync('Reset', event);
    // A new session, as upstream's next checkout of the worker is.
    _cwdSet = false;
    lastErrorSuspended = false;
    objects.clear();
    modules.clearFactoryResults();
    await _configure();
  });

  /// Ends the worker. Idempotent.
  // proto_session_test.dart closes sessions and registers teardown callbacks.
  // ignore: unnecessarily-public-code
  Future<void> close() async {
    await _channel.close();
    recorder?.close();
  }

  /// One turn of a feed, its prints to [sink]. A print failure is thrown in
  /// place of the turn's outcome, a crash included. A suspension the failed
  /// feed leaves is never answered, so the worker is killed rather than
  /// left waiting.
  ///
  /// A `Feed` without a `cwd` is given [_defaultCwd] while the session's
  /// working directory is not yet established, as upstream's pool does.
  Future<pb.ChildEvent> _feedTurn(
    pb.ParentRequest request,
    _PrintSink sink,
  ) async {
    lastErrorSuspended = false;
    final feed = request.whichKind() == pb.ParentRequest_Kind.feed;
    if (feed && !_cwdSet && request.feed.cwd.isEmpty) {
      request.feed.cwd = _defaultCwd;
    }
    final pb.ChildEvent event;
    try {
      event = await _channel.turn(request, onPrint: _printIn(recorder, sink));
    } on Object {
      sink.rethrowFailure();
      rethrow;
    }
    // The driver counts the directory as established once the request
    // reached the worker (upstream 1.2.0's pool: `if self.request_sent {
    // self.cwd_set = true; }`), whatever the reply: the worker adopts the
    // directory before it type-checks the snippet, so a feed the type check
    // refuses keeps the directory it was given. A feed the source-nesting
    // check refuses leaves the worker's directory as it was: the worker
    // answers that refusal before it adopts the directory, and the driver
    // names no directory afterwards. A request never sent (oversized)
    // threw above.
    if (feed) {
      _cwdSet = true;
    }
    if (sink.failed && leftSuspended(event)) {
      _channel.kill();
      recorder?.close();
    }
    sink.rethrowFailure();

    return event;
  }

  /// Sends the session configuration and requires an acknowledgment.
  Future<void> _configure() async {
    final configure = _config._toProto();
    if (bindings.stubModules.isNotEmpty) {
      configure.typeCheckStubs = bindings.stubs(_config.typeCheckStubs);
    }
    final request = pb.ParentRequest(configure: configure);
    final event = await _channel.turn(request);
    final kind = _configurationKind(event);
    if (kind == pb.ChildEvent_Kind.ok) return;
    if (kind != pb.ChildEvent_Kind.error) _desync('Configure', event);
    // Raised as any error is (upstream's PoolError::Runtime); the failed
    // checkout discards the worker, as upstream's drop does.
    _channel.kill();
    recorder?.close();
    _throwRaised(event.error);
  }

  /// [event] when it ends a feed's turn (`Complete` or a suspension).
  /// Throws the error it reports otherwise.
  pb.ChildEvent _turnEnd(pb.ChildEvent event) => switch (event.whichKind()) {
    pb.ChildEvent_Kind.complete ||
    pb.ChildEvent_Kind.nameLookup ||
    pb.ChildEvent_Kind.functionCall ||
    pb.ChildEvent_Kind.osCall ||
    pb.ChildEvent_Kind.resolveFutures => event,
    pb.ChildEvent_Kind.error => _throwFeedError(event),
    // Whatever the session's type check, as upstream classifies it.
    pb.ChildEvent_Kind.typingError => _throwFeedTypingError(event),
    // Never sent without the request that asks for it (dumps), or not
    // a feed's answer at all.
    _ => _violation('unexpected event: ${event.whichKind().name}'),
  };

  /// Throws the error an `Error` event is. One whose exception fails
  /// upstream's checks is a protocol violation, and the worker is killed.
  Never _throwRaised(pb.Error event) {
    if (!event.hasException()) _violation('error event with no exception');
    final error = raisedError(event.exception);
    if (error is MontyCrashedError) {
      _channel.kill();
      recorder?.close();
    }
    throw error;
  }

  /// Runs [body] as the one request in flight.
  Future<T> _guard<T>(Future<T> Function() body) async {
    if (_busy) {
      throw StateError(
        'a ProtoSession runs one request at a time; await the previous one',
      );
    }
    _busy = true;
    try {
      return await body();
    } finally {
      if (!_channel.isAlive) recorder?.close();
      _busy = false;
    }
  }

  /// The worker answered [request] with an event that cannot follow it.
  Never _desync(String request, pb.ChildEvent event) =>
      _violation('unexpected reply to $request: ${event.whichKind().name}');

  /// The worker answered against the protocol, so its state is unknown:
  /// kill it rather than guess (upstream's `protocol_violation`).
  Never _violation(String detail) {
    _channel.kill();
    recorder?.close();
    throw protocolError(detail);
  }
}

/// Preparing feeds without consuming the session's cwd default.
extension ProtoSessionFeed on ProtoSession {
  /// Encodes inputs, then validates explicit [cwd], before the caller builds
  /// a mount table. An omitted cwd chooses [firstMount] or `/` only while
  /// cwd is unestablished. The sent feed commits the choice, whatever its
  /// outcome. A successful load adopts its saved cwd independently of
  /// mounts.
  pb.ParentRequest prepareFeed(
    String code,
    Map<String, MontyValue> inputs, {
    String? cwd,
    String? firstMount,
    bool skipTypeCheck = false,
  }) {
    bindings.check(inputs);
    final request = feedRequest(
      code,
      inputs,
      cwd: cwd,
      skipTypeCheck: skipTypeCheck,
      objects: objects,
    );
    if (cwd == null && !_cwdSet) {
      request.feed.cwd = firstMount ?? _defaultCwd;
    }

    return request;
  }
}

/// Moving a session between workers: [dump] and [load], upstream's `Dump`
/// and `Load`.
extension ProtoSessionTransfer on ProtoSession {
  /// The session, idle or suspended, as the worker's opaque bytes
  /// (upstream's `Dump`). A pending suspension stays pending.
  ///
  /// Not one of the session's requests: a pool session's dump runs between
  /// the turns of a feed, as upstream's does, and the caller keeps it off a
  /// turn in flight. An error the worker reports in place of the bytes is
  /// thrown, and the session runs on.
  Future<Uint8List> dump() async {
    final event = await _channel.turn(pb.ParentRequest(dump: pb.Dump()));

    return switch (event.whichKind()) {
      pb.ChildEvent_Kind.dumpResult => Uint8List.fromList(
        event.dumpResult.state,
      ),
      pb.ChildEvent_Kind.error => _throwRaised(event.error),
      pb.ChildEvent_Kind.typingError => throw typingError(
        event.typingError.diagnostics,
      ),
      _ => _desync('Dump', event),
    };
  }

  /// Returns the restored suspension event and dump script name.
  Future<(pb.ChildEvent?, String?)> load(List<int> state) => _guard(() async {
    // Host objects are never part of a dump: a loaded session starts with
    // none (upstream's instance store starts empty). The factory results
    // are not part of a dump either: a loaded session resolves its own
    // modules again.
    objects.clear();
    modules.clearFactoryResults();
    final event = await _channel.turn(
      pb.ParentRequest(load: pb.Load(state: state)),
    );
    final kind = event.whichKind();
    if (kind == pb.ChildEvent_Kind.error) _throwRaised(event.error);
    if (kind != pb.ChildEvent_Kind.ok && !isSuspension(event)) {
      _desync('Load', event);
    }
    // The adopted dump carries the working directory (checkout.rs
    // `restore`, only once the load succeeded). The driver does not know
    // which directory that is, so it names none and the worker keeps it.
    _cwdSet = true;

    return (
      kind == pb.ChildEvent_Kind.ok ? null : event,
      event.hasRestoredScriptName() ? event.restoredScriptName : null,
    );
  });
}

/// Installing packages: [installDependencies], upstream's
/// `InstallDependencies`.
extension ProtoSessionInstall on ProtoSession {
  /// Asks the worker to install [requirements] (upstream's
  /// `InstallDependencies`), already checked with [checkRequirements].
  ///
  /// Returns when the worker answers `Ok`. The error it reports instead
  /// (the pure-Monty worker's refusal, or a failed install) is thrown, and
  /// the session runs on.
  Future<void> installDependencies(List<String> requirements) =>
      _guard(() async {
        final event = await _channel.turn(
          pb.ParentRequest(
            installDependencies: pb.InstallDependencies(
              requirements: requirements,
            ),
          ),
        );

        return switch (event.whichKind()) {
          pb.ChildEvent_Kind.ok => null,
          pb.ChildEvent_Kind.error => _throwRaised(event.error),
          _ => _desync('InstallDependencies', event),
        };
      });
}

/// Collects a feed's prints and passes each to the caller's callback,
/// awaiting it before the next.
///
/// A throwing callback must not escape into the channel mid-turn. As in
/// upstream's binding, the first failure is recorded and later prints are
/// dropped. The turn runs to its end, and the driver then throws the
/// failure, converted by [_printFailure] when it was thrown, as upstream's
/// print target converts it at once.
///
/// Nothing more is delivered once the feed is abandoned (its worker killed
/// by a deadline or a close while a callback ran): a callback that finally
/// returns does not lead to the next one, and one that finally throws is
/// not recorded.
final class _PrintSink {
  _PrintSink(
    this._onPrint, {
    required bool collect,
    required bool Function()? abandoned,
  }) : _collect = collect,
       _abandoned = abandoned;

  final List<(String, String)> prints = [];
  final PrintCallback? _onPrint;
  final bool Function()? _abandoned;
  final bool _collect;
  (MontyError, StackTrace)? _failure;

  /// Names this feed's print delivery ([deliverPrint]). A token of its own,
  /// so an overflow marked with it does not keep the sink alive.
  final Object _delivery = Object();

  Future<void> add(pb.Print print) async {
    for (final segment in print.segments) {
      if (_failure != null || _isAbandoned) return;
      final stream = segment.stream == pb.PrintStream.PRINT_STREAM_STDERR
          ? 'stderr'
          : 'stdout';
      if (_collect) prints.add((stream, segment.text));
      final onPrint = _onPrint;
      if (onPrint == null) continue;
      try {
        await deliverPrint(_delivery, () => onPrint(stream, segment.text));
      } on Object catch (error, stack) {
        // A failure from a callback that ended after the feed was abandoned
        // is ignored, like any late result: the abandonment is the outcome.
        if (!_isAbandoned) _failure = (_printFailure(error, _delivery), stack);

        return;
      }
    }
  }

  /// Whether the caller has given up on the feed.
  bool get _isAbandoned => _abandoned?.call() ?? false;

  /// Whether the callback failed.
  bool get failed => _failure != null;

  /// Throws the callback's failure, if there was one, with the callback's
  /// stack.
  void rethrowFailure() {
    if (_failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }
}

/// The error a print callback's throw [error] is raised as, in place of the
/// feed's outcome, as upstream's binding raises a print failure
/// (`finalize_turn`): a [MontyError] built from the Python exception
/// upstream's `exc_py_to_monty` would classify it as.
///
/// - An overflow a collector threw during [delivery], this feed's print
///   delivery ([isCollectorOverflow]), is raised as it is: the
///   `MemoryError` upstream's collectors raise.
/// - Any other throw is classified as a host function's is ([raisedFrom]):
///   an `ExternalException` raises its type and message, anything else
///   `Exception` with its `toString()`. A `SyntaxError` is
///   [MontySyntaxError], as upstream's `MontyError::new_err` raises it, and
///   every other type [MontyRuntimeError]. Neither has a traceback. The
///   record never crosses the wire, so its data is kept as the host gave it
///   ([RaisedRecord.fromHost]).
MontyError _printFailure(Object error, Object delivery) => switch (error) {
  MontyError overflow when isCollectorOverflow(overflow, delivery) => overflow,
  _ => recordError(RaisedRecord.fromHost(raisedFrom(error))),
};

/// Whether [event] is a suspension event that waits for the host's answer.
bool isSuspension(pb.ChildEvent event) => switch (event.whichKind()) {
  pb.ChildEvent_Kind.functionCall ||
  pb.ChildEvent_Kind.osCall ||
  pb.ChildEvent_Kind.nameLookup ||
  pb.ChildEvent_Kind.resolveFutures => true,
  _ => false,
};

/// Whether [event] carries `feed_suspended = true`.
bool _eventSuspended(pb.ChildEvent event) =>
    event.hasFeedSuspended() && event.feedSuspended;

/// Whether [event] left the worker suspended and awaiting a host answer
/// (upstream's `left_suspended`), including `Error` and `TypingError` replies
/// stamped with `feed_suspended = true`.
bool leftSuspended(pb.ChildEvent event) => switch (event.whichKind()) {
  pb.ChildEvent_Kind.functionCall ||
  pb.ChildEvent_Kind.osCall ||
  pb.ChildEvent_Kind.nameLookup ||
  pb.ChildEvent_Kind.resolveFutures => true,
  pb.ChildEvent_Kind.error ||
  pb.ChildEvent_Kind.typingError => _eventSuspended(event),
  _ => false,
};

extension on ProtoSession {
  Never _throwFeedError(pb.ChildEvent event) {
    lastErrorSuspended = _eventSuspended(event);
    _throwRaised(event.error);
  }

  Never _throwFeedTypingError(pb.ChildEvent event) {
    lastErrorSuspended = _eventSuspended(event);
    throw typingError(event.typingError.diagnostics);
  }
}

/// How one [ProtoSession.feed] runs.
final class FeedOptions {
  /// The options. See each field.
  const FeedOptions({bool collectPrints = true, bool Function()? abandoned})
    : _collectPrints = collectPrints,
      _abandoned = abandoned;

  /// Whether [FeedResult.prints] lists everything printed.
  final bool _collectPrints;

  /// Whether the caller has given up on the feed. Once true, no further
  /// print is delivered.
  final bool Function()? _abandoned;
}

/// Session settings, sent to the worker in `Configure`: the parameters of
/// upstream's `checkout`, as one record until the cutover.
final class SessionConfig {
  /// Creates the settings. A null setting keeps upstream's default.
  const SessionConfig({
    this.scriptName = 'main.py',
    this.limits,
    this.typeCheck = false,
    this.typeCheckStubs,
    this.hostBindings,
    this.typeCheckFormat,
    this.typeCheckColor = false,
    this.assertMessageAnnotations,
    this.printFlushInterval,
    OsPolicy? osPolicy,
    Map<String, ModuleRegistration>? externalModules,
  }) : _osPolicy = osPolicy,
       _externalModules = externalModules;

  /// The file name tracebacks report for fed code.
  final String scriptName;

  /// The session's resource limits. Null leaves every one off, the
  /// recursion depth and suspensions at 1000.
  final ResourceLimits? limits;

  /// Whether each fed snippet is type-checked before it runs.
  ///
  /// A rejected snippet throws [MontyTypingError] without executing.
  final bool typeCheck;

  /// Stub file contents for the type check.
  final String? typeCheckStubs;

  /// The declared callable set selected before Configure.
  final HostBindings? hostBindings;

  /// How the type check renders its diagnostics: one of [_typeCheckFormats],
  /// ASCII case ignored. Null is `full`.
  final String? typeCheckFormat;

  /// Whether the `full` and `concise` diagnostics carry ANSI colour.
  final bool typeCheckColor;

  /// How many bytes of each operand an `assert` failure message shows. 0
  /// turns the annotations off (upstream's `False`), null keeps the
  /// worker's default (120, upstream's `True`).
  final int? assertMessageAnnotations;

  /// How long the worker may hold printed text before it sends it. Zero
  /// sends each line as it ends, null keeps the worker's default.
  final Duration? printFlushInterval;

  /// The clock, zone, sleep and randomness the session gets. Null is
  /// upstream's default policy.
  final OsPolicy? _osPolicy;

  /// The host modules the session offers, by name, as typed registrations.
  ///
  /// The map is kept as it is and read live, as upstream reads
  /// `external_modules`: an entry added, replaced or removed after the
  /// session opened is seen by the next import. Valid entries are
  /// [ModuleRegistration] values. A name is checked when it is looked up.
  final Map<String, ModuleRegistration>? _externalModules;

  /// The longest one `time.sleep` the parent waits for this session: the
  /// policy's system-sleep maximum, else upstream's 10 s.
  Duration get systemSleepMax =>
      _osPolicy?.systemSleepMax ?? const OsPolicy().systemSleepMax;

  /// The longest one system sleep is charged, in nanoseconds (see
  /// `OsPolicyInternal.systemSleepCapNanos`).
  BigInt get systemSleepCapNanos =>
      (_osPolicy ?? const OsPolicy()).systemSleepCapNanos;

  /// The OS policy retained by the checkout configuration.
  OsPolicy? get osPolicy => _osPolicy;

  /// The live module map retained by the checkout configuration.
  Map<String, ModuleRegistration>? get externalModules => _externalModules;

  /// Throws [ArgumentError] for a setting upstream refuses, with upstream's
  /// message, before any frame is sent.
  void validate() {
    limits?.validate();
    final format = typeCheckFormat;
    if (format != null) parseTypeCheckFormat(format);
    _validateAssertMessageAnnotations(assertMessageAnnotations);
    _validatePrintFlushInterval(printFlushInterval);
    _osPolicy?.validate();
  }

  pb.Configure _toProto() {
    final flush = printFlushInterval;
    final format = typeCheckFormat;

    return pb.Configure(
      scriptName: scriptName,
      protocolVersion: protocolVersion,
      montyVersion: _driverVersion,
      limits: limits?.toProto(),
      assertMessageAnnotations: assertMessageAnnotations,
      printFlushIntervalMs: flush == null ? null : printFlushIntervalMs(flush),
      typeCheck: typeCheck ? true : null,
      typeCheckStubs: typeCheckStubs,
      typeCheckFormat: format == null ? null : parseTypeCheckFormat(format),
      typeCheckColor: typeCheckColor ? true : null,
      osPolicy: _osPolicy?.toProto(),
      executionClock: pb.ExecutionClock.WALL,
    );
  }
}

/// Receives one run of printed text and delays the next run until completion.
typedef PrintCallback = FutureOr<void> Function(String stream, String text);

/// What a feed produced.
// aot_worker.dart consumes the result returned by feed.
// ignore: unnecessarily-public-code
final class FeedResult {
  /// Creates a result.
  const FeedResult._(this.value, this.prints);

  /// The value of the snippet's last expression. [MontyNone] for a
  /// statement.
  final MontyValue value;

  /// Everything printed during the feed, in order, as (stream, text) where
  /// stream is `stdout` or `stderr`.
  // aot_worker.dart reads the collected prints.
  // ignore: unnecessarily-public-code
  final List<(String, String)> prints;
}

/// The value at [root] of [reader], whose structure is checked: one that does
/// not build is a protocol violation, ended by [violation] (upstream's
/// "invalid payload from worker").
MontyValue _built(
  ArenaReader reader,
  int root,
  Never Function(String detail) violation,
) {
  try {
    return reader[root];
  } on FormatException catch (e) {
    violation('invalid payload from worker: ${e.message}');
  }
}

/// [host]'s answer to the suspension [event]. A failure that escapes
/// preparing it kills [channel]'s worker before it is rethrown: the worker
/// is left waiting on an answer that never comes, and upstream discards the
/// checkout on any error from a function call, a name lookup or the pending
/// futures. An OS call is the exception: upstream propagates its failure
/// and keeps the checkout, so only a protocol violation kills there.
Future<pb.ParentRequest?> _answer(
  HostAnswers host,
  pb.ChildEvent event,
  MontyChannel channel,
) async {
  try {
    return await host.answer(event);
  } on Object catch (e) {
    final protocol = e is MontyCrashedError && e.cause == CrashCause.protocol;
    if (protocol || event.whichKind() != pb.ChildEvent_Kind.osCall) {
      channel.kill();
    }
    rethrow;
  }
}

/// The working directory a session's first feed switches to: upstream's
/// default when that feed has no mounts.
const String _defaultCwd = '/';

/// The `Feed` request running [code] with [inputs] bound first. A host
/// object's wrapper among them registers in [objects].
///
/// Encoded as upstream's pool encodes it: the arena always present (empty
/// without inputs) and proto3 defaults left out, as prost leaves them out.
/// [cwd] switches the sandbox's working directory before the code runs:
/// it is checked after [inputs] are encoded, as upstream checks it
/// ([_checkedCwd]). Without it the `cwd` is the session's to add (see
/// [ProtoSession]).
// proto_session_test.dart checks feed cwd encoding and omission.
// ignore: unnecessarily-public-code
pb.ParentRequest feedRequest(
  String code,
  Map<String, MontyValue> inputs, {
  // proto_session_test.dart builds feed requests that omit this argument.
  // ignore: unnecessary-optional-parameters
  String? cwd,
  // proto_session_test.dart builds feed requests that omit this argument.
  // ignore: unnecessary-optional-parameters
  bool skipTypeCheck = false,
  // proto_session_test.dart builds feed requests that omit this argument.
  // ignore: unnecessary-nullable-parameters, unnecessary-optional-parameters
  HostObjects? objects,
}) {
  final feed = pb.Feed();
  if (code.isNotEmpty) feed.code = code;
  if (skipTypeCheck) feed.skipTypeCheck = true;
  final writer = ArenaWriter(objects: objects);
  for (final MapEntry(:key, :value) in inputs.entries) {
    final index = encodingInput(() => writer.add(value));
    feed.inputs.add(
      pb.NamedRef(
        name: key.isEmpty ? null : key,
        value: index == 0 ? null : index,
      ),
    );
  }
  feed.values = writer.arena;
  if (cwd != null) feed.cwd = _checkedCwd(cwd);

  return pb.ParentRequest(feed: feed);
}

/// [cwd] as the worker takes it, its trailing slashes trimmed (`/` for the
/// root), as upstream's `validate_cwd` gives it.
///
/// Throws [MontyRuntimeError] with Python `ValueError` and upstream's text
/// for a path that is not absolute or holds a NUL. The session runs on.
String _checkedCwd(String cwd) {
  final String message;
  if (cwd.contains('\u0000')) {
    message = 'cwd must not contain NUL bytes: ${rustDebug(cwd)}';
  } else if (!cwd.startsWith('/')) {
    message = 'cwd must be an absolute POSIX path: ${rustDebug(cwd)}';
  } else {
    final trimmed = cwd.replaceFirst(RegExp(r'/+$'), '');

    return trimmed.isEmpty ? '/' : trimmed;
  }

  throw recordError(RaisedRecord('ValueError', message, const []));
}

/// Checks [requirements] as upstream's pool does before it sends them:
/// each one, in order, must hold something and must not start with `-`
/// (uv would read it as an option), after trimming.
///
/// Throws [MontyRuntimeError] (`ValueError`) with upstream's text for the
/// first that fails (`validate_requirement`). The session runs on.
void checkRequirements(List<String> requirements) {
  for (final requirement in requirements) {
    final start = _firstNonSpace(requirement);
    final String problem;
    if (start == requirement.length) {
      problem = 'must not be empty';
    } else if (requirement.codeUnitAt(start) == 0x2d) {
      problem = "must not start with '-' (it would be parsed as a uv option)";
    } else {
      continue;
    }

    throw recordError(
      RaisedRecord(
        'ValueError',
        'invalid requirement ${rustDebug(requirement)}: $problem',
        const [],
      ),
    );
  }
}

/// The index of the first code unit of [s] that Rust's `str::trim` keeps
/// (not `White_Space`), or its length when there is none. Not Dart's
/// `trim`, which also strips U+FEFF.
int _firstNonSpace(String s) {
  var i = 0;
  while (i < s.length && _rustSpace.contains(s.codeUnitAt(i))) {
    i++;
  }

  return i;
}

/// Unicode `White_Space`, as Rust's `char::is_whitespace`.
const Set<int> _rustSpace = {
  0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0x85, 0xa0, 0x1680, //
  0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008,
  0x2009, 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000,
};

/// Throws [ArgumentError] for a requirement Python cannot pass as a `str`
/// to the binding: one with an unpaired surrogate, upstream's
/// `UnicodeEncodeError`, raised for the first such element before any
/// requirement is checked.
void checkRequirementsText(List<String> requirements) {
  for (final requirement in requirements) {
    final unencodable = surrogateEncodeError(requirement);
    if (unencodable != null) {
      throw ArgumentError.value(requirement, 'requirements', unencodable);
    }
  }
}

/// Throws [ArgumentError] for a [cwd] Python cannot pass as a `str` to the
/// binding: one with an unpaired surrogate, upstream's
/// `UnicodeEncodeError`, raised before anything else.
void checkCwdText(String? cwd) {
  if (cwd == null) return;
  final unencodable = surrogateEncodeError(cwd);
  if (unencodable != null) throw ArgumentError.value(cwd, 'cwd', unencodable);
}

/// Throws [ArgumentError] for a negative print flush interval, with
/// upstream's message.
void _validatePrintFlushInterval(Duration? interval) {
  final refusal = interval == null ? null : durationRefusal(interval);
  if (refusal != null) {
    throw ArgumentError.value(
      interval,
      'printFlushInterval',
      'invalid print_flush_interval: $refusal',
    );
  }
}

/// The wire's flush interval in milliseconds: 0 for zero, else at least 1
/// and at most `u32::MAX` (upstream's `flush_interval_ms`).
// session_settings_test.dart checks flush rounding and saturation.
// ignore: unnecessarily-public-code
int printFlushIntervalMs(Duration interval) {
  if (interval == Duration.zero) return 0;
  final ms = interval.inMilliseconds;
  if (ms < 1) return 1;

  return ms > _u32Max ? _u32Max : ms;
}

const int _u32Max = 0xffffffff;

/// Validates the assertion-annotation byte limit.
///
/// Zero disables annotations even though upstream's refusal text names one as
/// the lower bound.
void _validateAssertMessageAnnotations(int? value) {
  if (value != null && (value < 0 || value > _u32Max)) {
    throw ArgumentError.value(
      value,
      'assertMessageAnnotations',
      'assert_message_annotations int value must be between 1 and 2**32 - 1',
    );
  }
}

/// The diagnostic formats `typeCheckFormat` takes, as upstream names them.
const Map<String, pb.TypeCheckFormat> _typeCheckFormats = {
  'full': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_FULL,
  'concise': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_CONCISE,
  'azure': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_AZURE,
  'json': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_JSON,
  'jsonlines': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_JSON_LINES,
  'rdjson': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_RDJSON,
  'pylint': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_PYLINT,
  'gitlab': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_GITLAB,
  'github': pb.TypeCheckFormat.TYPE_CHECK_FORMAT_GITHUB,
};

/// The format [name] names, matched as upstream matches it (ASCII case
/// ignored, `json-lines` also accepted). Throws [ArgumentError] with
/// upstream's message for any other name.
// session_settings_test.dart checks format aliases and rejection.
// ignore: unnecessarily-public-code
pb.TypeCheckFormat parseTypeCheckFormat(String name) {
  final key = _asciiLower(name);

  return _typeCheckFormats[key == 'json-lines' ? 'jsonlines' : key] ??
      (throw ArgumentError.value(
        name,
        'typeCheckFormat',
        "unknown type check format '$name', expected one of: "
            '${_typeCheckFormats.keys.join(', ')}',
      ));
}

String _asciiLower(String s) => String.fromCharCodes(
  s.codeUnits.map((c) => c >= 0x41 && c <= 0x5a ? c + 0x20 : c),
);

/// Preserves checkout attribution through asynchronous print delivery.
PrintHandler _printIn(TelemetryRecorder? recorder, _PrintSink sink) =>
    (print) => inRecordingScope(recorder, () => sink.add(print));

pb.ChildEvent_Kind _configurationKind(pb.ChildEvent event) {
  final kind = event.whichKind();
  if (kind == pb.ChildEvent_Kind.sessionRefused) {
    throw ArgumentError(event.sessionRefused.message, 'SessionConfig');
  }

  return kind;
}

Future<ProtoSession> _sessionWithModules(
  MontyChannel channel,
  SessionConfig config,
  FrozenHostBindings bindings,
) async {
  final rawModules = config._externalModules ?? <String, Object?>{};
  final modules = HostModules(
    externalModules: await bindings.modules(rawModules),
  );
  final session = ProtoSession._(
    channel,
    config,
    modules,
    bindings,
    config.hostBindings == null ? rawModules : modules.externalModules,
  );

  return session;
}
