part of 'monty_session.dart';

final class _SessionClose {
  _SessionClose(this.lease, this.recorder) {
    lease.observeDisposal(
      _release.complete,
      onUnavailable: () {
        if (safe.isCompleted) _settle();
      },
    );
    unawaited(_observe());
  }

  final WorkerLease lease;
  final TelemetryRecorder? recorder;
  final safe = Completer<void>();
  final receipt = Completer<InterpreterCloseReceipt>();
  final clock = Stopwatch()..start();
  final _release = Completer<void>();
  Timer? _timer;
  Duration? _deadline;
  Object? _firstCause;
  bool _started = false;
  bool _released = false;
  bool _expired = false;

  Future<void> get release => _release.future;

  void start(Future<void> Function() teardown) {
    if (_started) return;
    _started = true;
    unawaited(_run(teardown));
  }

  void fail(Object error) => _firstCause ??= error;

  void shorten(Duration remaining) {
    if (receipt.isCompleted) return;
    final deadline = clock.elapsed + remaining;
    final current = _deadline;
    if (current != null && current <= deadline) return;
    _deadline = deadline;
    _timer?.cancel();
    _timer = Timer(remaining.isNegative ? Duration.zero : remaining, _expire);
  }

  Future<void> _run(Future<void> Function() teardown) async {
    try {
      await teardown();
    } on Object catch (error) {
      fail(error);
      lease.kill(reason: 'discarded', outcome: 'error');
    }
    _handoff();
  }

  Future<void> _observe() async {
    await release;
    _released = true;
    if (safe.isCompleted) _settle();
  }

  void _expire() {
    if (receipt.isCompleted) return;
    _expired = true;
    lease.kill(reason: 'close_deadline', outcome: 'error');
    _handoff();
    _settle();
  }

  void _handoff() {
    if (safe.isCompleted) return;
    recorder?.seal();
    safe.complete();
    if (_released || lease.releaseEvidenceUnavailable) _settle();
  }

  void _settle() {
    if (receipt.isCompleted) return;
    _timer?.cancel();
    clock.stop();
    receipt.complete(
      InterpreterCloseReceipt(
        firstCause: lease.firstFailure ?? _firstCause,
        deadlineExpired: _expired,
        releasePending: !_released,
        releaseEvidenceUnavailable: lease.releaseEvidenceUnavailable,
        resourceRelease: release,
      ),
    );
  }
}

extension on _LeasedSession {
  _SessionClose get _closeState {
    final existing = _closing;
    if (existing != null) return existing;

    return _closing = _SessionClose(_hold.lease, _proto.recorder);
  }

  Future<void> _close() async {
    _hold.ending.close();
    _dropped.detach(_hold);
    // Sleeps end now: no timer outlives the session, and a drive waiting on
    // one goes on to fail as finished.
    _feedHost?.dispose();
    _snapshots?._host.dispose();
    // Queued feeds fail as finished, one after another.
    _handOff();
    // A host callback is running (no turn of its own in flight: none, or a
    // dump's): its call fails now, and the callback's result, when it
    // comes, is dropped.
    final pending = _failTurn;
    final ownTurn = _channel.inTurn && !_channel.dumping;
    if (!ownTurn) pending?.call();
    final lease = _hold.lease;
    if (lease.isReleased) return;
    if (_channel.inTurn) return _hold.abandon();
    try {
      await lease.release();
    } on Object catch (error) {
      _closeState.fail(error);
    }
  }
}

Completer<T> _turnOutcome<T>(_LeasedSession session) {
  final outcome = Completer<T>();
  session._failTurn = () {
    if (!outcome.isCompleted) {
      outcome.completeError(_finishedError(), StackTrace.current);
    }
  };

  return outcome;
}

abstract interface class _InterpreterClose {
  /// Settles after Reset or dispatch revocation and checkout telemetry drain.
  Future<void> get safeCleanup;

  /// Settles only after confirmed reusable return or interpreter retirement.
  Future<void> get resourceRelease;

  /// Closes within a remaining monotonic budget, joining any active close.
  /// A later budget can only shorten the deadline. X0 and X1 use the receipt
  /// to run cleanup hooks and retain ownership until interpreter release.
  Future<InterpreterCloseReceipt> closeBounded(Duration remaining);
}

/// Owns one teardown, its monotonic deadline and eventual release observation.
