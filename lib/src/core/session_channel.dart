part of 'monty_session.dart';

/// Runs serialized worker turns under the session budgets and deadlines.
///
/// An execution turn uses the earliest of the pool request timeout, remaining
/// feed duration plus feed grace, and turn duration plus turn grace. A null
/// timeout removes that term, while a null duration limit or grace removes its
/// duration term. Host callback time falls between turns and is not counted.
/// An expired deadline kills the worker and throws [MontyCrashedError].
final class _SessionChannel implements MontyChannel, TelemetryChannel {
  _SessionChannel(_Hold hold, this._options, SessionConfig config)
    : _hold = hold,
      _budget = SessionBudget(config),
      _telemetry = (() => hold.lease.channel as TelemetryChannel);

  /// Whether a protocol turn is in flight.
  bool inTurn = false;

  /// Whether the turn in flight is a dump's, which runs between a call's
  /// turns and belongs to none of them.
  bool dumping = false;

  /// Turns other than dumps waiting for the channel: a call's next turn,
  /// queued behind a dump.
  int waitingCalls = 0;

  /// Whether the last turn ended in a suspension still awaiting the host's
  /// answer (upstream's `pending`).
  bool pendingSuspension = false;

  /// Called when a turn ends in a suspension: the turn is free while the
  /// host answers.
  void Function()? onSuspended;

  final _Hold _hold;
  final PoolOptions _options;

  /// The checkout's suspension and sleep budgets, which a turn-ending event
  /// is admitted against.
  final SessionBudget _budget;

  /// Completes when the turn in flight ends.
  Completer<void>? _turnOver;

  // Read on access so a non-telemetry channel fails when it is used.
  final TelemetryChannel Function() _telemetry;

  @override
  TelemetryRecorder? get recorder => _telemetry().recorder;

  @override
  set recorder(TelemetryRecorder? value) => _telemetry().recorder = value;

  @override
  int? get telemetryPid => _telemetry().telemetryPid;

  @override
  bool get isAlive => !_hold.isFinished && _hold.lease.channel.isAlive;

  /// Completes when the turn in flight ends. A caller that must find the
  /// channel free rechecks [inTurn] after it, in the same synchronous step
  /// as what it then does: another waiter may have taken the channel first.
  Future<void> get turnOver => (_turnOver ??= Completer<void>()).future;

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) async {
    // Turns are serialized, as upstream's checkout lock serializes them: a
    // feed's next turn waits for a dump made from its host code. A free
    // channel starts the turn in this same synchronous step.
    final waiting = request.whichKind() == pb.ParentRequest_Kind.dump ? 0 : 1;
    while (inTurn) {
      waitingCalls += waiting;
      await turnOver;
      waitingCalls -= waiting;
    }
    final wasPending = _take(request);
    try {
      return await _runTurn(this, request, onPrint, wasPending);
    } finally {
      _give(request);
    }
  }

  /// The session's close owns the worker's end. The driver never closes.
  @override
  Future<void> close() async => kill();

  @override
  void kill() {
    if (_hold.ending.closed) return;
    _hold.lease.kill(reason: 'discarded', outcome: 'error');
  }

  /// Takes the channel for [request], now free, and returns whether a
  /// suspension was pending.
  ///
  /// A feed is refused while one is: checked with the channel held, as
  /// upstream checks `pending` under its lock, so a feed that waited out a
  /// dump still finds it. A dump leaves the session as it was, suspended or
  /// not (upstream keeps `pending` across a Dump, an error reply included).
  /// A load starts with the dump's budget to come (upstream's restore:
  /// `begin_load`).
  bool _take(pb.ParentRequest request) {
    if (_hold.isFinished) throw _finishedError();
    final kind = request.whichKind();
    final wasPending = pendingSuspension;
    if (kind == pb.ParentRequest_Kind.feed && wasPending) {
      throw _pendingError();
    }
    inTurn = true;
    dumping = kind == pb.ParentRequest_Kind.dump;
    if (!dumping) pendingSuspension = false;
    if (kind == pb.ParentRequest_Kind.load) _budget.beginLoad();

    return wasPending;
  }

  /// Gives the channel back after [request]'s turn, however it ended: a
  /// load no reply decided gets the session's budget back (`end_load`),
  /// the next waiting turn may start, and a turn that left a suspension
  /// pending frees the session's turn while the host answers. A dump
  /// changes neither: the call it ran beside still holds the turn.
  void _give(pb.ParentRequest request) {
    if (request.whichKind() == pb.ParentRequest_Kind.load) _budget.endLoad();
    final dump = dumping;
    inTurn = false;
    dumping = false;
    final over = _turnOver;
    _turnOver = null;
    over?.complete();
    if (pendingSuspension && !dump) onSuspended?.call();
  }

  /// [request]'s turn-ending event. A suspension past the budget, or a
  /// system sleep past the sleep budget, is replaced by the reply to the
  /// `AbortFeed` sent in its place.
  Future<pb.ChildEvent> _turnWithBudget(
    pb.ParentRequest request,
    PrintHandler? onPrint,
  ) async {
    final channel = _hold.lease.channel;
    final event = await channel.turn(request, onPrint: onPrint);
    final exceeded = _budget.admit(event);
    if (exceeded == null) return event;
    final pb.ChildEvent reply;
    try {
      reply = await channel.turn(
        pb.ParentRequest(abortFeed: pb.AbortFeed(exception: exceeded)),
        onPrint: onPrint,
      );
    } on MontyCrashedError catch (crash) {
      // Lost while the abort was written: upstream's context says so.
      if (crash.context != sendingRequest) rethrow;
      throw inContext(crash, abortingFeed);
    }
    final kind = reply.whichKind();
    if (kind == pb.ChildEvent_Kind.error) {
      // The reply's limits count as any event's do; an Error suspends
      // nothing, so it cannot itself be over budget.
      _budget.admit(reply);

      return reply;
    }
    kill();
    throw protocolError(
      'worker answered AbortFeed with something other than an Error',
    );
  }

  /// The deadline passed: kill the worker and fail [done].
  void _expire(Completer<pb.ChildEvent> done, Duration limit) {
    kill();
    if (done.isCompleted) return;
    done.completeError(
      crashedError(
        CrashCause.killed,
        detail:
            'monty worker killed after exceeding request timeout of '
            '${rustDuration(limit)}',
        timedOut: true,
      ),
      StackTrace.current,
    );
  }

  Duration? _deadline(pb.ParentRequest request) {
    final timeout = _options.requestTimeout;
    if (!_isExecution(request)) return timeout;
    if (request.whichKind() == pb.ParentRequest_Kind.feed) {
      _budget.beginFeed();
    }
    final feed = _backstop(
      _budget.feedBudget,
      _budget.reportedFeedExecution,
      _options.feedDurationLimitGrace,
    );
    final turn = _backstop(
      _budget.turnBudget,
      Duration.zero,
      _options.turnDurationLimitGrace,
    );

    return _earliest(_earliest(timeout, feed), turn);
  }
}

/// An oversized request, as upstream reports it: a `RuntimeError` the
/// caller can catch, the session still usable.
MontyError _oversized(FrameTooLargeException error) => recordError(
  RaisedRecord(
    'RuntimeError',
    'request frame of ${error.length} bytes exceeds the maximum of '
        '${error.max} bytes',
    const [],
  ),
);

/// Requests that run sandbox code, which the duration backstops bound.
bool _isExecution(pb.ParentRequest request) => switch (request.whichKind()) {
  pb.ParentRequest_Kind.feed ||
  pb.ParentRequest_Kind.resumeCall ||
  pb.ParentRequest_Kind.resumeNameLookup ||
  pb.ParentRequest_Kind.resumeFutures => true,
  _ => false,
};

/// What [budget] has left after [used], plus [grace]. Null when either the
/// budget or its grace is unset.
Duration? _backstop(Duration? budget, Duration used, Duration? grace) {
  if (budget == null || grace == null) return null;
  final left = budget - used;

  return (left.isNegative ? Duration.zero : left) + grace;
}

Duration? _earliest(Duration? a, Duration? b) {
  if (a == null) return b;
  if (b == null) return a;

  return a < b ? a : b;
}

Future<pb.ChildEvent> _runTurn(
  _SessionChannel channel,
  pb.ParentRequest request,
  PrintHandler? onPrint,
  bool wasPending,
) async {
  // One deadline for the whole turn: print delivery, and an abort the
  // suspension budget sends in its place, as upstream's request_turn.
  // The turn ends at the first of: its own end, the deadline, a close.
  // The timer is cancelled however it ends, so a turn left waiting on
  // a print callback holds no timer.
  final limit = channel._deadline(request);
  final done = channel._hold.turn = Completer<pb.ChildEvent>();
  final deadline = limit == null ? null : Completer<void>();
  final timer = limit == null
      ? null
      : Timer(limit, () {
          deadline?.complete();
          channel._expire(done, limit);
        });
  unawaited(_settle(done, channel._turnWithBudget(request, onPrint)));
  try {
    final event = await done.future;
    channel.pendingSuspension = channel.dumping
        ? wasPending
        : leftSuspended(event);

    return event;
  } on FrameTooLargeException catch (error, stack) {
    // Refused before a byte was written: the worker never saw it and
    // waits where it was, suspended or not (upstream's send_request).
    channel.pendingSuspension = wasPending;
    Error.throwWithStackTrace(_oversized(error), stack);
    // Transport crashes retire the lease before the driver handles them.
  } on MontyCrashedError catch (error, stack) {
    channel._hold.ending.deadline = deadline?.future;
    Error.throwWithStackTrace(await channel._hold.end(error), stack);
  } finally {
    channel._hold.ending.deadline = null;
    timer?.cancel();
    channel._hold.turn = null;
  }
}
