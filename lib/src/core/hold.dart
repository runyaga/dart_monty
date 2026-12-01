part of 'monty_session.dart';

/// A session's hold on its worker: the lease, and whether the session was
/// closed. Shared by the session and its channel.
final class _Hold {
  _Hold(this.lease);

  final WorkerLease lease;

  final ending = _HoldEnd();

  /// Whether the session has been fed or loaded: a load is only for a fresh
  /// session (upstream's `used`).
  bool used = false;

  /// The turn in flight, if any: what [abandon] fails.
  Completer<pb.ChildEvent>? turn;

  /// Whether no call can run any more: closed, or the worker gone.
  bool get isFinished => ending.closed || lease.isReleased;

  /// Claims the session for a load, which only a fresh one takes.
  void claimFresh() {
    if (used) {
      throw StateError(
        'load_session / load_snapshot is only valid on a fresh session, '
        'before any feed_run / feed_start / load_session / load_snapshot',
      );
    }
    used = true;
  }

  /// Kills the worker during a turn and fails that turn at once, so a close
  /// need not wait for a turn stuck in a print callback.
  void abandon() {
    final error = crashedError(
      CrashCause.killed,
      detail: 'monty worker killed: the session was closed during a turn',
    );
    lease.firstFailure ??= error;
    lease.kill();
    final current = turn;
    if (current == null || current.isCompleted) return;
    current.completeError(
      error,
      StackTrace.current,
    );
  }

  /// Waits for disposal, session close or the turn deadline to report a crash.
  Future<MontyError> end(MontyCrashedError crash) async {
    lease.firstFailure ??= crash;
    lease.kill(reason: 'discarded', outcome: 'error');
    await _waitForDisposal(
      lease,
      ending.stop,
    );
    if (crash.cause != CrashCause.outOfMemory) return crash;

    return _memoryLimitError();
  }
}

MontyError _memoryLimitError() => recordError(
  const RaisedRecord(
    'MemoryError',
    'the worker exceeded its memory limit and was terminated',
    [],
  ),
);

Future<void> _waitForDisposal(
  WorkerLease lease,
  Future<void> stop,
) async {
  Future<void>? disposal;
  final unavailable = Completer<void>();
  lease.observeDisposal(
    (released) => disposal = released,
    onUnavailable: unavailable.complete,
  );
  final released = disposal;
  if (released == null) {
    throw StateError('The lease did not report its disposal future');
  }
  await Future.any([released, stop, unavailable.future]);
}

/// Signals session close and the deadline that bounds crash reporting.
final class _HoldEnd {
  Future<void>? deadline;
  final _closed = Completer<void>();

  bool get closed => _closed.isCompleted;
  Future<void> get stop => Future.any([_closed.future, ?deadline]);

  void close() => _closed.complete();
}
