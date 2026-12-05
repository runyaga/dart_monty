/// A scriptable session for testing host code without a worker.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:dart_monty/src/core/fake_answers.dart';
import 'package:dart_monty/src/core/fake_script.dart';
import 'package:dart_monty/src/core/fake_worker.dart';
import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/monty_session.dart';
import 'package:dart_monty/src/core/mount/mount_dir.dart';
import 'package:dart_monty/src/core/proto_session.dart' hide FeedOptions;
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/arena_nodes.dart'
    show exceptionTypeNames;
import 'package:dart_monty/src/protocol/arena_writer.dart';
import 'package:dart_monty/src/protocol/interpreter_close_receipt.dart';
import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/protocol/monty_snapshot.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:fixnum/fixnum.dart';

/// The scripting half of [FakeMontySession]: the `will*` events and the
/// record of what the session ran and answered.
abstract class _FakeScripting {
  const _FakeScripting._(FakeScript script, FakeWorker worker)
    : _script = script,
      _worker = worker;

  final FakeScript _script;
  final FakeWorker _worker;

  /// Scripts a host-function call and returns its feed-local identifier.
  ///
  /// With [allowEagerAwait], Python awaits the call immediately and no
  /// [willAwait]
  /// event is needed. A plain value is not awaitable, so [willAwait] then
  /// ends the feed with `TypeError`. A function marked by `coroutine` supplies
  /// a future. An unsendable argument throws [ArgumentError].
  int willCall(
    String name, {
    List<MontyValue> args = const [],
    Map<String, MontyValue> kwargs = const {},
    bool allowEagerAwait = false,
  }) {
    final id = _script.nextCallId;
    final writer = ArenaWriter();
    final call = pb.FunctionCall(
      functionName: name,
      args: [for (final a in args) scriptedValue(writer, a)],
      kwargs: _scriptedKwargs(writer, kwargs),
      callId: id,
      allowEagerAwait: allowEagerAwait,
    )..values = writer.arena;
    _script.add(
      FakeCall(
        name,
        id,
        pb.ChildEvent(functionCall: call),
        eager: allowEagerAwait,
      ),
    );

    return id;
  }

  /// Scripts an OS call and returns its feed-local identifier.
  ///
  /// Arguments use the worker wire form. For example, `os.getenv('A')` has
  /// arguments `('A', None)`. A path is a [MontyPath] or [MontyString]. Only
  /// `Path.mkdir` reads the boolean `parents` and `exist_ok` keyword
  /// arguments. An unsupported name or invalid argument throws
  /// [ArgumentError].
  int willCallOs(
    String name, {
    List<MontyValue> args = const [],
    Map<String, MontyValue> kwargs = const {},
    bool allowEagerAwait = false,
  }) {
    final id = _script.nextCallId;
    final call = _osCall(name, args, kwargs)
      ..callId = id
      ..allowEagerAwait = allowEagerAwait;
    _script.add(
      FakeCall(name, id, pb.ChildEvent(osCall: call), eager: allowEagerAwait),
    );

    return id;
  }

  /// Scripts a bare reference to [name], undefined in the sandbox.
  void willLookup(String name) => _script.add(FakeLookup(name));

  /// Scripts Python awaiting the identified host futures.
  ///
  /// [gathered] selects `asyncio.gather` semantics and its error text. Only a
  /// future answer is awaitable. A plain value ends the feed with `TypeError`:
  /// `'<type>' object can't be awaited`, or `An asyncio.Future, a coroutine or
  /// an awaitable is required` for a gather.
  /// The `asyncio.sleep` and `system.async_sleep` OS calls are exceptions
  /// because the worker wraps their values in settled futures. An identifier
  /// missing from the current feed throws [ArgumentError].
  void willAwait(List<int> callIds, {bool gathered = false}) {
    if (callIds.isEmpty) {
      throw ArgumentError.value(callIds, 'callIds', 'awaits nothing');
    }
    final known = _script.openCallIds;
    for (final id in callIds) {
      if (!known.contains(id)) {
        throw ArgumentError.value(id, 'callIds', 'no such call in this feed');
      }
    }
    _script.add(FakeAwait(List.unmodifiable(callIds), gathered: gathered));
  }

  /// Scripts [text] printed to [stream], `stdout` or `stderr`.
  void willPrint(String stream, String text) {
    if (stream != 'stdout' && stream != 'stderr') {
      throw ArgumentError.value(stream, 'stream', 'not stdout or stderr');
    }
    _script.add(FakePrint(text, stream));
  }

  /// Scripts the feed's end with [value].
  ///
  /// Throws [ArgumentError] for a value a worker could not send.
  void willReturn(MontyValue value) {
    ArenaWriter().add(value);
    _script.add(FakeReturn(value));
  }

  /// Scripts the feed ending with an uncaught sandbox exception.
  ///
  /// [line] adds one traceback frame, with [column] defaulting to 1.
  /// `json.JSONDecodeError` accepts the structured attributes documented by
  /// [ExternalException]. Unicode errors also accept `encoding`, `object`,
  /// `start`, `end`, and `reason`. An unknown exception type or an unsendable
  /// attribute throws [ArgumentError].
  void willRaise(
    String excType, {
    String? message,
    Map<String, MontyValue> attributes = const {},
    int? line,
    int? column,
  }) {
    if (!exceptionTypeNames.contains(excType)) throw unknownExcType(excType);
    attributes.values.forEach(ArenaWriter().add);
    _script.add(
      FakeRaise(
        _sandboxException(excType, message, attributes),
        line: line,
        column: column,
      ),
    );
  }

  /// Scripts Python catching the exception the answer to the event before
  /// raised. The script then runs on.
  ///
  /// Throws [StateError] unless the event before is a call, a lookup or an
  /// await.
  void willCatch() {
    if (_script.lastOpen is! FakeCall &&
        _script.lastOpen is! FakeLookup &&
        _script.lastOpen is! FakeAwait) {
      throw StateError('willCatch() must follow a call, a lookup or an await');
    }
    _script.add(const FakeCatch());
  }

  /// Scripts a protocol turn kept in flight until [gate] completes: `close`
  /// meanwhile kills the turn, and other calls queue.
  void willHold(Future<void> gate) => _script.add(FakeHold(gate));

  /// Scripts the worker dying: the feed throws `MontyCrashedError` and the
  /// session is finished.
  void willCrash({bool timedOut = false}) =>
      _script.add(FakeCrash(timedOut: timedOut));

  /// Returns the code of each feed the session ran, in order, in a new list.
  List<String> snapshotFeeds() => List.unmodifiable(_worker.feeds);

  /// The code of each feed the session ran, in order.
  List<String> get feeds => snapshotFeeds();

  /// Returns the host answers in send order, in a new list.
  List<FakeAnswer> snapshotAnswers() => List.unmodifiable(_worker.log.answers);

  /// The host answers in send order.
  List<FakeAnswer> get answers => snapshotAnswers();
}

List<pb.NodePair> _scriptedKwargs(
  ArenaWriter writer,
  Map<String, MontyValue> kwargs,
) => [
  for (final MapEntry(:key, :value) in kwargs.entries)
    pb.NodePair(
      key: writer.add(MontyString(key)),
      value: scriptedValue(writer, value),
    ),
];

/// The session's lifecycle over the scripted worker: opened on the first
/// call, closed once.
class _ScriptedLink {
  _ScriptedLink(this._worker);

  /// Whether [close] has run.
  bool isClosed = false;
  final safe = Completer<void>();
  final released = Completer<void>();

  final FakeWorker _worker;
  Future<MontySession>? _opening;
  MontySession? _session;
  Monty? _pool;
  Future<void>? _closing;

  _ScriptedClose? _boundedClose;

  Future<void> close() => _closing ??= _close();

  /// Runs [body] on the session over the scripted worker: at once when it
  /// is open, so calls keep their order and timing.
  Future<T> call<T>(Future<T> Function(MontySession session) body) {
    // Refused at once, as a closed session refuses, while the close is
    // still on its way to the session underneath.
    if (isClosed) return Future.error(StateError('the session is finished'));
    final session = _session;
    if (session != null) return body(session);

    return _opened(body);
  }

  Future<void> _close() async {
    isClosed = true;
    final opening = _opening;
    try {
      // The session's close takes its usual path: Reset when idle, a kill
      // with a turn in flight.
      await _closeScriptedSession(_session, opening);
    } on Object catch (error) {
      (_boundedClose ??= _ScriptedClose(this)).fail(error);
    } finally {
      await _pool?.close();
      await _worker.close();
      _finishScriptedSignals(this);
    }
  }

  Future<T> _opened<T>(Future<T> Function(MontySession session) body) async =>
      body(await (_opening ??= _open()));

  Future<MontySession> _open() async {
    final pool = _pool = await startMonty(
      const PoolOptions(minProcesses: 0, maxProcesses: 1),
      open: () => PendingSpawn((_) async => _worker),
    );

    final session = _session = await pool.checkout();
    unawaited(_observeSafe(session));
    unawaited(_observeRelease(session));

    return session;
  }
}

void _finishScriptedSignals(_ScriptedLink link) {
  if (!link.safe.isCompleted) link.safe.complete();
  if (link._session == null && !link.released.isCompleted) {
    link.released.complete();
  }
}

Future<void> _closeScriptedSession(
  MontySession? session,
  Future<MontySession>? opening,
) async {
  if (session != null) {
    await session.close();
  } else if (opening != null) {
    await (await opening).close();
  }
}

/// Owns one frozen receipt and the shortest requested close deadline.
final class _ScriptedClose {
  _ScriptedClose(this._link);

  final _ScriptedLink _link;
  final _receipt = Completer<InterpreterCloseReceipt>();
  final _clock = Stopwatch();
  Duration? _deadline;
  Timer? _timer;
  Object? _firstCause;

  Future<InterpreterCloseReceipt> bounded(Duration remaining) {
    if (_releasedWithoutSession(_link)) _finishReceipt(expired: false);
    if (_receipt.isCompleted) return _receipt.future;
    _clock.start();
    _link.isClosed = true;
    final deadline = _clock.elapsed + remaining;
    final current = _deadline;
    if (current == null || deadline < current) {
      _deadline = deadline;
      _timer?.cancel();
      _timer = Timer(remaining.isNegative ? Duration.zero : remaining, _expire);
      if (current == null) {
        unawaited(_bounded());
      } else if (_link._session case final session?) {
        unawaited(_takeReceipt(session.closeBounded(remaining)));
      }
    }

    return _receipt.future;
  }

  void fail(Object error) => _firstCause ??= error;

  Future<void> _bounded() async {
    try {
      final session = _link._session ?? await _link._opening;
      if (session != null) {
        final remaining = (_deadline ?? _clock.elapsed) - _clock.elapsed;
        await _takeReceipt(session.closeBounded(remaining));
      } else {
        await _link.close();
        _finishReceipt(expired: false);
      }
    } on Object catch (error) {
      _firstCause ??= error;
      await _link.close();
      _finishReceipt(expired: false);
    }
  }

  Future<void> _takeReceipt(Future<InterpreterCloseReceipt> closing) async {
    final receipt = await closing;
    _completeReceipt(
      InterpreterCloseReceipt(
        firstCause: receipt.firstCause,
        deadlineExpired: receipt.deadlineExpired,
        releasePending: receipt.releasePending,
        releaseEvidenceUnavailable: receipt.releaseEvidenceUnavailable,
        resourceRelease: _link.released.future,
      ),
    );
    unawaited(_link.close());
  }

  void _expire() {
    if (_receipt.isCompleted) return;
    final session = _link._session;
    if (session != null) {
      unawaited(_takeReceipt(session.closeBounded(Duration.zero)));

      return;
    }
    _firstCause ??= crashedError(
      CrashCause.killed,
      detail: 'monty worker killed: close deadline expired during opening',
    );
    _link._worker.kill();
    if (!_link.safe.isCompleted) _link.safe.complete();
    unawaited(_link.close());
    _finishReceipt(expired: true);
  }

  void _finishReceipt({required bool expired}) => _completeReceipt(
    InterpreterCloseReceipt(
      firstCause: _firstCause,
      deadlineExpired: expired,
      releasePending: !_link.released.isCompleted,
      releaseEvidenceUnavailable: false,
      resourceRelease: _link.released.future,
    ),
  );

  void _completeReceipt(InterpreterCloseReceipt receipt) {
    if (_receipt.isCompleted) return;
    _timer?.cancel();
    _clock.stop();
    _receipt.complete(receipt);
  }
}

extension on _ScriptedLink {
  Future<void> _observeSafe(MontySession session) async {
    await session.safeCleanup;
    if (!safe.isCompleted) safe.complete();
  }

  Future<void> _observeRelease(MontySession session) async {
    await session.resourceRelease;
    if (!released.isCompleted) released.complete();
  }
}

mixin _FakeLifecycle implements MontySession {
  _ScriptedLink get _link;

  @override
  Future<void> get safeCleanup => _link.safe.future;

  @override
  Future<void> get resourceRelease => _link.released.future;

  @override
  Future<void> close() => _link.close();

  @override
  Future<InterpreterCloseReceipt> closeBounded(Duration remaining) =>
      (_link._boundedClose ??= _ScriptedClose(_link)).bounded(remaining);
}

/// Drives host code from a queued worker script without running Python.
///
/// Each feed consumes one queue segment through its next [willReturn],
/// [willRaise], or [willCrash], with call identifiers restarting at zero. A
/// feed without a complete segment throws [StateError]. A sandbox exception
/// raised by a host answer drops the remaining events in that segment unless
/// [willCatch] follows the answer.
///
/// The fake does not type-check, so `skipTypeCheck` has no effect and no
/// `MontyTypingError` is produced. It ignores resource limits and retains no
/// working directory. Only an empty dependency list succeeds. Dump and load
/// operations throw [UnsupportedError], and [workerPid] is null.
/// The shared session driver enforces 1000 suspensions. A feed beyond that
/// limit fails with `RuntimeError: suspension limit 1000 exceeded`. Host-object
/// wrappers are refused with [ArgumentError]. A scripted `SyntaxError` becomes
/// `MontySyntaxError`, while every other scripted exception becomes
/// `MontyRuntimeError`.
///
/// This adapts `example/core/01_one_shot.dart` with a scripted result.
///
/// ```dart
/// import 'package:dart_monty/dart_monty.dart';
/// import 'package:dart_monty/dart_monty_testing.dart';
///
/// final session = FakeMontySession()..willReturn(const MontyInt(1024));
/// try {
///   final result = await session.feedRun('2 ** 10');
///   assert(result == const MontyInt(1024));
/// } finally {
///   await session.close();
/// }
/// ```
final class FakeMontySession extends _FakeScripting
    with _FakeLifecycle
    implements MontySession {
  /// A session with nothing scripted.
  factory FakeMontySession() => FakeMontySession._((script: FakeScript()));

  FakeMontySession._(({FakeScript script}) parts)
    : this._over((script: parts.script, worker: FakeWorker(parts.script)));

  FakeMontySession._over(({FakeScript script, FakeWorker worker}) parts)
    : _link = _ScriptedLink(parts.worker),
      super._(parts.script, parts.worker);

  @override
  final _ScriptedLink _link;

  /// Whether [close] has run.
  bool get isClosed => _link.isClosed;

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
  }) => _link.call(
    (s) => s.feedRun(
      code,
      inputs: inputs,
      externalLookup: externalLookup,
      printCallback: printCallback,
      mount: mount,
      cwd: cwd,
      os: os,
      skipTypeCheck: skipTypeCheck,
    ),
  );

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
  }) => _link.call(
    (s) => s.feedStart(
      code,
      inputs: inputs,
      externalLookup: externalLookup,
      printCallback: printCallback,
      mount: mount,
      cwd: cwd,
      os: os,
      skipTypeCheck: skipTypeCheck,
    ),
  );

  @override
  Future<void> installDependencies(List<String> requirements) =>
      Future.sync(() {
        // Read and checked when called, as the session does, not when the
        // fake's session opens.
        final taken = [...requirements];
        checkRequirementsText(taken);

        return _link.call((s) => s.installDependencies(taken));
      });

  @override
  Future<void> loadSession(Uint8List state) async => throw _noDump;

  @override
  Future<MontySnapshot> loadSnapshot(
    Uint8List state, {
    List<MountDir> mount = const [],
    Map<String, MontyValue> externalLookup = const {},
    PrintCallback? printCallback,
    OsHandler? os,
  }) async => throw _noDump;

  @override
  Future<Uint8List> dump() async => throw _noDump;

  @override
  int? get workerPid => null;
}

/// Builds the worker exception for a sandbox-raised type.
pb.RaisedException _sandboxException(
  String excType,
  String? message,
  Map<String, MontyValue> attributes,
) {
  final raised = raisedException(excType, message, attributes);
  if (_unicodeData(attributes) case final data?
      when excType.startsWith(
        'Unicode',
      )) {
    raised.data = pb.ExcData(unicode: data);
  }

  return raised;
}

pb.UnicodeErrorData? _unicodeData(Map<String, MontyValue> attributes) {
  if (attributes case {
    'encoding': MontyString(value: final encoding),
    'start': MontyInt(value: final start),
    'end': MontyInt(value: final end),
    'reason': MontyString(value: final reason),
  } when start >= 0 && end >= 0) {
    final data = pb.UnicodeErrorData(
      encoding: encoding,
      start: Int64(start),
      end: Int64(end),
      reason: reason,
    );
    switch (attributes['object']) {
      case MontyBytes(:final value):
        data.objectBytes = value;
      case MontyString(:final value):
        data.objectStr = value;
      default:
        return null;
    }

    return data;
  }

  return null;
}

final UnsupportedError _noDump = UnsupportedError(
  'FakeMontySession has no dump or load; test them against a real session',
);

/// The worker's `OsCall` for [name] with [args] and [kwargs], as the
/// session decodes it (`osCallParts`).
pb.OsCall _osCall(
  String name,
  List<MontyValue> args,
  Map<String, MontyValue> kwargs,
) {
  final build = _osCalls[name];
  if (build == null) throw _OsArgs(name, args, kwargs).bad();

  return build(_OsArgs(name, args, kwargs));
}

/// A scripted OS call's arguments, read as the worker's fields.
final class _OsArgs {
  const _OsArgs(this.name, this.args, this.kwargs);

  final String name;
  final List<MontyValue> args;
  final Map<String, MontyValue> kwargs;

  ArgumentError bad() => ArgumentError.value(
    '$name$args$kwargs',
    'name',
    'not an OS call a worker sends',
  );

  String path([int i = 0]) => switch (args.elementAtOrNull(i)) {
    MontyPath(:final value) || MontyString(:final value) => value,
    _ => throw bad(),
  };

  String str(int i) => switch (args.elementAtOrNull(i)) {
    MontyString(:final value) => value,
    _ => throw bad(),
  };

  double float() => switch (args.firstOrNull) {
    MontyFloat(:final value) => value,
    MontyInt(:final value) => value.toDouble(),
    _ => throw bad(),
  };

  Int64 size() => switch (args.firstOrNull) {
    MontyInt(:final value) when value >= 0 => Int64(value),
    _ => throw bad(),
  };

  bool flag(String key) => switch (kwargs[key]) {
    MontyBool(:final value) => value,
    null => false,
    _ => throw bad(),
  };

  List<int> bytes() => switch (args.elementAtOrNull(1)) {
    MontyBytes(:final value) => value,
    _ => throw bad(),
  };

  pb.OsCall_TextWrite text() => pb.OsCall_TextWrite(path: path(), data: str(1));

  pb.OsCall_BytesWrite data() =>
      pb.OsCall_BytesWrite(path: path(), data: bytes());

  pb.OsCall getenv() {
    final writer = ArenaWriter();
    final fallback = args.elementAtOrNull(1) ?? const MontyNone();

    return pb.OsCall(
      getenv: pb.OsCall_Getenv(
        key: str(0),
        default_2: scriptedValue(writer, fallback),
      ),
      values: writer.arena,
    );
  }

  pb.OsCall_DateTimeNow now() => switch (args.firstOrNull) {
    MontyTimeZone(:final offsetSeconds, name: final zone) =>
      pb.OsCall_DateTimeNow(
        tz: pb.TimeZone(offsetSeconds: offsetSeconds, name: zone),
      ),
    MontyNone() || null => pb.OsCall_DateTimeNow(),
    _ => throw bad(),
  };
}

/// Maps each supported OS function name to its worker fields.
final Map<String, pb.OsCall Function(_OsArgs a)> _osCalls = {
  'Path.exists': (a) => pb.OsCall(exists: a.path()),
  'Path.is_file': (a) => pb.OsCall(isFile: a.path()),
  'Path.is_dir': (a) => pb.OsCall(isDir: a.path()),
  'Path.is_symlink': (a) => pb.OsCall(isSymlink: a.path()),
  'Path.read_text': (a) => pb.OsCall(readText: a.path()),
  'Path.read_bytes': (a) => pb.OsCall(readBytes: a.path()),
  'Path.stat': (a) => pb.OsCall(stat: a.path()),
  'Path.iterdir': (a) => pb.OsCall(iterdir: a.path()),
  'Path.resolve': (a) => pb.OsCall(resolve: a.path()),
  'Path.absolute': (a) => pb.OsCall(absolute: a.path()),
  'Path.unlink': (a) => pb.OsCall(unlink: a.path()),
  'Path.rmdir': (a) => pb.OsCall(rmdir: a.path()),
  'Path.write_text': (a) => pb.OsCall(writeText: a.text()),
  'Path.append_text': (a) => pb.OsCall(appendText: a.text()),
  'Path.write_bytes': (a) => pb.OsCall(writeBytes: a.data()),
  'Path.append_bytes': (a) => pb.OsCall(appendBytes: a.data()),
  'open': (a) => pb.OsCall(
    open: pb.OsCall_Open(path: a.path(), mode: a.str(1)),
  ),
  'Path.mkdir': (a) => pb.OsCall(
    mkdir: pb.OsCall_Mkdir(
      path: a.path(),
      parents: a.flag('parents'),
      existOk: a.flag('exist_ok'),
    ),
  ),
  'Path.rename': (a) => pb.OsCall(
    rename: pb.OsCall_Rename(src: a.path(), dst: a.path(1)),
  ),
  'os.getenv': (a) => a.getenv(),
  'os.environ': (_) => pb.OsCall(getEnviron: pb.Unit()),
  'date.today': (_) => pb.OsCall(dateToday: pb.Unit()),
  'datetime.now': (a) => pb.OsCall(dateTimeNow: a.now()),
  'os.urandom': (a) => pb.OsCall(
    urandom: pb.OsCall_Urandom(size: a.size()),
  ),
  'time.time': (a) => pb.OsCall(time: pb.OsCall_TimeCall(caller: a.str(0))),
  'time.sleep': (a) => pb.OsCall(sleep: pb.OsCall_Sleep(seconds: a.float())),
  'system.sleep': (a) => pb.OsCall(
    systemSleep: pb.OsCall_Sleep(seconds: a.float()),
  ),
  'asyncio.sleep': (a) => pb.OsCall(
    asyncSleep: pb.OsCall_AsyncSleep(delay: a.float()),
  ),
  'system.async_sleep': (a) => pb.OsCall(
    asyncSystemSleep: pb.OsCall_AsyncSleep(delay: a.float()),
  ),
};

bool _releasedWithoutSession(_ScriptedLink link) =>
    link._session == null && link.released.isCompleted;
