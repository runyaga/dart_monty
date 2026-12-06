part of 'monty_session.dart';

/// One `feedStart`'s drive: the session it runs on, the answers its
/// snapshots' `resumeAuto` gives (with the coroutines they started), and
/// where its prints go. It resumes the snapshots it hands out.
final class _FeedDrive implements SnapshotDriver {
  _FeedDrive(this._session, this._host, this._print)
    : _scriptName = _session._config.scriptName,
      _traceEntry = _session._proto.recorder?.bridge.currentContext;

  final _LeasedSession _session;
  final HostAnswers _host;
  final PrintCallback _print;
  final Object? _traceEntry;

  /// The script name the drive's snapshots report: the session's, or a
  /// restored dump's.
  String _scriptName;

  /// The suspension the drive's unspent snapshot stands for. A resume spends
  /// its snapshot before the next one exists, so only the latest snapshot
  /// can be unspent.
  pb.ChildEvent _suspended = pb.ChildEvent();

  @override
  Future<MontySnapshot> resumeCall(
    FunctionSnapshot snapshot,
    ExternalResult result,
  ) {
    checkExternalResult(result);
    final callId = snapshot.callId;
    final request = switch (result) {
      ExternalReturnValue(:final value) => encodingInput(
        () => resumeValue(callId, value, objects: _host.objects),
      ),
      ExternalException(:final excType, :final message, :final attributes) =>
        resumeWith(
          callId,
          pb.ExtFunctionResult(
            error: raisedException(excType.name, message, attributes),
          ),
        ),
      ExternalFuture() => resumeWith(
        callId,
        pb.ExtFunctionResult(future: callId),
      ),
    };

    return _resume(snapshot, request);
  }

  @override
  Future<MontySnapshot> resumeNotHandled(FunctionSnapshot snapshot) {
    if (!snapshot.isOsFunction) {
      throw StateError(
        'resume_not_handled() is only valid for OS function snapshots',
      );
    }

    return _resume(
      snapshot,
      resumeWith(
        snapshot.callId,
        pb.ExtFunctionResult(notHandled: pb.Unit()),
      ),
    );
  }

  @override
  Future<MontySnapshot> resumeCallAuto(FunctionSnapshot snapshot) async {
    snapshot.spend();
    // No host code for a session already finished; one that finishes while
    // it runs fails the turn below.
    if (_session._hold.isFinished) throw _finishedError();
    // The payload passed upstream's checks when the snapshot was made
    // (_callSnapshot, _osSnapshot), so the host answer cannot reject it.
    final event = _suspended;

    // Host code runs outside the protocol turn, as upstream's does, but
    // inside the session's call: a close meanwhile Resets the worker and
    // fails the resume at once, and the host's late answer is dropped.
    return _session._withTurn(() async {
      final pb.ParentRequest request;
      try {
        request = snapshot.isOsFunction
            ? await _host.osCall(event.osCall, parentSleeps: false)
            : await _host.call(event.functionCall);
      } on Object {
        // The worker is left waiting on an answer that never comes:
        // upstream discards the checkout. No step() follows to end the feed.
        _host.dispose();
        _session._channel.kill();
        rethrow;
      }

      return step(request);
    }, feed: false);
  }

  @override
  Future<MontySnapshot> resumeLookup(
    NameLookupSnapshot snapshot,
    MontyValue? value,
  ) {
    final pb.ParentRequest request;
    if (value == null) {
      request = pb.ParentRequest(
        resumeNameLookup: pb.ResumeNameLookup(undefined: pb.Unit()),
      );
    } else {
      final writer = ArenaWriter(objects: _host.objects);
      final index = encodingInput(() => writer.add(value));
      request = pb.ParentRequest(
        resumeNameLookup: pb.ResumeNameLookup(
          values: writer.arena,
          value: index,
        ),
      );
    }

    return _resume(snapshot, request);
  }

  @override
  Future<MontySnapshot> resumeLookupAuto(NameLookupSnapshot snapshot) async {
    snapshot.spend();
    // No host code for a session already finished, as resumeCallAuto.
    if (_session._hold.isFinished) throw _finishedError();

    return _session._withTurn(() {
      final pb.ParentRequest request;
      try {
        request = _host.lookup(
          snapshot.variableName,
          objectId: snapshot.objectId,
        );
      } on Object {
        // A value the writer refuses is never answered: upstream discards
        // the checkout. No step() follows to release this feed's resources.
        _host.dispose();
        _session._channel.kill();
        rethrow;
      }

      return step(request);
    }, feed: false);
  }

  @override
  Future<MontySnapshot> resumeFutures(
    FutureSnapshot snapshot,
    Map<int, ExternalSettledResult> results,
  ) {
    final answers = <(int, ExternalAnswer)>[];
    for (final MapEntry(:key, value: result) in results.entries) {
      checkExternalResult(result);
      switch (result) {
        case ExternalReturnValue(:final value):
          answers.add((key, ExternalAnswer.value(value)));
        case ExternalException(
          :final excType,
          :final message,
          :final attributes,
        ):
          answers.add((
            key,
            ExternalAnswer.error(
              raisedException(excType.name, message, attributes),
            ),
          ));
      }
    }

    // A value the writer refuses throws here, before the snapshot is spent.
    return _resume(
      snapshot,
      encodingInput(
        () => futuresRequest(answers, objects: _host.objects, strict: true),
      ),
    );
  }

  @override
  Future<MontySnapshot> resumeFuturesAuto(FutureSnapshot snapshot) async {
    snapshot.spend();
    if (_session._hold.isFinished) throw _finishedError();

    // The wait is inside the session's call, as resumeCallAuto's host code
    // is: a close meanwhile fails the resume at once.
    return _session._withTurn(() async {
      final pb.ParentRequest request;
      try {
        request = await _host.settle();
      } on Object {
        // Nothing can settle the worker's wait, or the results cannot be
        // prepared: the session ends, as upstream discards the checkout, and
        // the error is rethrown. No step() follows, so end the feed here.
        _host.dispose();
        _session._channel.kill();
        rethrow;
      }

      return step(request);
    }, feed: false);
  }

  @override
  Future<Uint8List> dumpSnapshot(SuspendedSnapshot snapshot) async {
    final session = _session;
    _refuseInPrint(session);
    final channel = session._channel;
    // Checked with the channel free, in the same synchronous step as the
    // Dump is sent, as upstream checks under the lock: a resume in flight
    // has spent the snapshot.
    while (channel.inTurn) {
      await channel.turnOver;
    }
    if (snapshot.isSpent) {
      throw StateError('cannot dump a snapshot that has already been resumed');
    }
    if (session._hold.isFinished) throw _finishedError();

    return session._proto.dump();
  }

  /// Loads [state] and returns the snapshot of the suspension it
  /// re-announces, under the dump's script name. An idle dump finishes the
  /// session.
  Future<MontySnapshot> restore(Uint8List state) async {
    try {
      final (event, scriptName) = await _session._proto.load(state);
      if (event == null) {
        // The wrong kind of dump: the session ends, as upstream discards it.
        _session._channel.kill();
        throw recordError(
          const RaisedRecord(
            'RuntimeError',
            'this dump is an idle session — use load_session() to restore it',
            [],
          ),
        );
      }
      // The dump's own, unless the worker did not say.
      _scriptName = scriptName ?? _scriptName;
      _suspended = event;

      return _suspension(event);
    } on Object {
      _host.dispose();
      rethrow;
    }
  }

  /// Sends [request] as one turn and returns the snapshot of how it ended.
  /// A feed that ends, done or failed, ends its sleeps too. An error reply
  /// carrying `feed_suspended = true` keeps the feed's host alive so the
  /// outstanding suspension remains resumable.
  Future<MontySnapshot> step(pb.ParentRequest request) async {
    try {
      final snapshot = await _step(request);
      if (snapshot is MontyComplete) _host.dispose();

      return snapshot;
    } on Object {
      if (!_session._proto.lastErrorSuspended) _host.dispose();
      rethrow;
    }
  }

  Future<MontySnapshot> _step(pb.ParentRequest request) async {
    final session = _session;
    // A dead worker, or a request too large to send, is mapped by the
    // session channel, at the transport.
    final event = await session._proto.step(
      request,
      onPrint: _leasedPrint(session, _printingIn(session, _print)),
      abandoned: () => session._hold.isFinished,
    );
    if (event.whichKind() == pb.ChildEvent_Kind.complete) {
      return _completion(session._proto, event.complete);
    }
    _suspended = event;

    return _suspension(event);
  }

  Future<MontySnapshot> _resume(
    SuspendedSnapshot snapshot,
    pb.ParentRequest request,
  ) {
    snapshot.spend();

    return _session._withTurn(() => step(request), feed: false);
  }

  /// The snapshot of the suspension [event].
  SuspendedSnapshot _suspension(pb.ChildEvent event) {
    final script = _scriptName;

    final snapshot = switch (event.whichKind()) {
      pb.ChildEvent_Kind.functionCall => _callSnapshot(
        this,
        script,
        event.functionCall,
        _session._hold.lease,
        _host.objects.lookup,
      ),
      pb.ChildEvent_Kind.osCall => _osSnapshot(
        this,
        script,
        event.osCall,
        _session._hold.lease,
        _host.objects.lookup,
      ),
      pb.ChildEvent_Kind.nameLookup => Snapshots.nameLookup(
        this,
        _position(event.nameLookup.position),
        script,
        variableName: event.nameLookup.name,
        objectId: event.nameLookup.hasObjectId()
            ? uuidString(event.nameLookup.objectId.data)
            : null,
      ),
      pb.ChildEvent_Kind.resolveFutures => Snapshots.futures(
        this,
        _position(event.resolveFutures.position),
        script,
        pendingCallIds: event.resolveFutures.pendingCallIds,
      ),
      // coverage:ignore-start
      // ProtoSession.step returns turn ends only, and step took Complete.
      _ => throw StateError('not a suspension: ${event.whichKind().name}'),
      // coverage:ignore-end
    };

    return snapshot
      ..capturedTraceContext = _session._proto.recorder?.context(_traceEntry);
  }
}

/// The completion [complete] of a feed on [proto]: its structure is checked
/// now, so an arena upstream rejects is a protocol violation of this turn,
/// and the value is built on each read of its output, as upstream converts
/// it per access. A value that fails to convert throws from the read and
/// leaves the session as it was.
///
/// It keeps the host-object lookup, not the session, so a completion held
/// on to does not keep an abandoned session from its finalizer.
MontyComplete _completion(ProtoSession proto, pb.Complete complete) {
  proto.completeReader(complete);
  final hosts = proto.objects.lookup;

  return Snapshots.complete(
    () => ArenaReader(complete.values, hosts: hosts)[complete.value],
  );
}

/// The snapshot of a host function [call], for [driver] under [script].
///
/// Its arguments arena and roots are checked now, as upstream's
/// `into_call_args` checks them when the frame arrives: one it rejects is a
/// protocol violation, which ends the session ([lease] is killed). Their
/// values share one reader and are built on the first argument read.
FunctionSnapshot _callSnapshot(
  SnapshotDriver driver,
  String script,
  pb.FunctionCall call,
  WorkerLease lease,
  HostObjectLookup hosts,
) {
  final ArenaReader reader;
  try {
    reader = checkCallArgs(call, hosts);
  } on MontyCrashedError {
    lease.kill(reason: 'discarded', outcome: 'error');
    rethrow;
  }

  return Snapshots.function(
    driver,
    _position(call.position),
    script,
    (
      functionName: call.functionName,
      callId: call.callId,
      isOsFunction: false,
      allowEagerAwait: call.allowEagerAwait,
      objectId: call.hasObjectId() ? uuidString(call.objectId.data) : null,
      arguments: () => callArgs(call, reader),
      keywords: () => callKwargs(call, reader),
    ),
  );
}

/// The snapshot of an OS [call], for [driver] under [script]. A payload
/// upstream could never produce is a protocol violation, which ends the
/// session: [lease] is killed.
FunctionSnapshot _osSnapshot(
  SnapshotDriver driver,
  String script,
  pb.OsCall call,
  WorkerLease lease,
  HostObjectLookup hosts,
) {
  final OsCallParts parts;
  try {
    parts = osCallParts(call, hosts: hosts);
  } on FormatException catch (error) {
    lease.kill(reason: 'discarded', outcome: 'error');
    throw protocolError('invalid OS call payload: ${error.message}');
  }
  final (name, args, kwargs) = parts;

  return Snapshots.function(
    driver,
    _position(call.position),
    script,
    (
      functionName: name,
      callId: call.callId,
      isOsFunction: true,
      // A worker's eager bit on a call no future may answer is dropped, as
      // upstream drops it.
      allowEagerAwait: call.allowEagerAwait && acceptsFuture(name),
      objectId: null,
      arguments: () => args,
      keywords: () => kwargs,
    ),
  );
}

/// [range] as a [SourceRange], its file name cut to 256 UTF-8 bytes as
/// upstream's `SourceRange::new` cuts every suspension's position. An unset
/// one (a worker that predates the field) is [unknownSourceRange], as
/// upstream reads it.
SourceRange _position(pb.SourceRange range) => range == pb.SourceRange()
    ? unknownSourceRange
    : SourceRange(
        filename: cutSourceFilename(range.filename),
        start: range.start,
        end: range.end,
      );
