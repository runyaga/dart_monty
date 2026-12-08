/// How a session answers the worker's calls on the host's behalf: host
/// functions, OS calls, name lookups and pending futures, as upstream's
/// async binding answers them.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dart_monty/src/core/host_bindings.dart';
import 'package:dart_monty/src/core/host_invocation.dart';
import 'package:dart_monty/src/core/mount/mount_dir.dart';
import 'package:dart_monty/src/protocol/arena_nodes.dart'
    show rustDebug, uuidString;
import 'package:dart_monty/src/protocol/arena_reader.dart';
import 'package:dart_monty/src/protocol/arena_writer.dart';
import 'package:dart_monty/src/protocol/declarations/host_default.dart';
import 'package:dart_monty/src/protocol/frame_scan.dart' show parseRustMessage;
import 'package:dart_monty/src/protocol/host_objects.dart';
import 'package:dart_monty/src/protocol/monty_error.dart'
    show MontyCrashedError, MontyRuntimeError, encodingInput, protocolError;
import 'package:dart_monty/src/protocol/monty_snapshot.dart'
    show ExternalException;
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_exception.g.dart'
    show PythonException;
import 'package:dart_monty/src/protocol/python_rules.dart'
    show decimalLiteral, isValidIdentifier, moduleNameError, pythonRepr;
import 'package:dart_monty/src/protocol/values/double_text.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:dart_monty/src/protocol/values/os_call_not_handled_exception.dart';
import 'package:dart_monty/src/transport/mount/mount_feed_table.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';

part 'host_answers_imports.dart';
part 'host_answers_mounts.dart';
part 'host_answers_type_hints.dart';
part 'host_declaration_hints.dart';

/// Registers an [ExternalModule] directly or through a lazy factory.
final class ModuleRegistration {
  /// Wraps an [ExternalModule] for registration in `withSession`.
  const ModuleRegistration.module(ExternalModule module)
    : _module = module,
      _factory = null;

  /// Registers a factory whose successful result is cached per session.
  const ModuleRegistration.factory(FutureOr<ExternalModule> Function() factory)
    : _module = null,
      _factory = factory;

  final ExternalModule? _module;
  final FutureOr<ExternalModule> Function()? _factory;
}

/// Converts a host throw with the protocol's Python exception mapping.
pb.RaisedException raisedFrom(Object error) => encodeHostException(error);

/// A host function Python can call by name.
///
/// Throw [ExternalException] to raise a chosen Python exception. Any other
/// throw raises `Exception` with its text ([raisedFrom]).
typedef ProtoExternalFunction =
    FutureOr<MontyValue> Function(
      List<MontyValue> args,
      Map<String, MontyValue> kwargs,
    );

/// Answers an OS call after no mount handles it.
///
/// A synchronous [OsCallNotHandledException] declines the call. The sandbox
/// then raises `PermissionError` for filesystem calls and `RuntimeError` for
/// other calls. A future failure with that exception raises `TypeError`, so a
/// handler that can decline must be synchronous and may return futures for
/// calls it accepts. [ExternalException] selects a Python exception. Any other
/// throw becomes `Exception` with its text.
///
/// [name] passes through without validation. Path arguments are lexically
/// normalized [MontyPath] values. Write and append calls return the character
/// or byte count written.
///
/// A future returned for `asyncio.sleep` or `system.async_sleep` becomes the
/// sandbox coroutine and its value is ignored. Other future results are
/// awaited as answers. For `os.getenv`, the handler must return the second
/// positional argument when the key is absent because the worker does not
/// apply that default.
typedef OsHandler =
    FutureOr<Object?> Function(
      String name,
      List<MontyValue> args,
      Map<String, MontyValue> kwargs,
    );

/// Where an OS call goes before the OS handler: the mount table's own call,
/// or a route the host injected.
///
/// The route answers with the encoded reply, or null when it declines the
/// call, as the mount table's own call does.
typedef _MountRoute = List<int>? Function(List<int>);

/// Marks a host function as a Python coroutine.
///
/// An eagerly awaited call waits in place. Other calls produce pending
/// futures, so `asyncio.gather` can run several concurrently. An unmarked host
/// function waits for its returned future before answering the call.
FutureOr<T> Function(List<MontyValue>, Map<String, MontyValue>) coroutine<T>(
  FutureOr<T> Function(List<MontyValue>, Map<String, MontyValue>) function,
) {
  FutureOr<T> marked(List<MontyValue> args, Map<String, MontyValue> kwargs) =>
      function(args, kwargs);
  _coroutines[marked] = true;
  _declaredCoroutines[marked] =
      Zone.current[FrozenHostBindings] as bool? ?? false;

  return marked;
}

/// Whether [function] was marked by [coroutine].
// host_answers_test.dart checks plain and coroutine-marked functions.
// ignore: unnecessarily-public-code, unused-code
bool isCoroutine(ProtoExternalFunction function) =>
    _coroutines[function] ?? false;

final Expando<bool> _coroutines = Expando('coroutine');
final Expando<bool> _declaredCoroutines = Expando('declared coroutine');

/// Whether the named OS call accepts a future answer.
bool acceptsFuture(String name) =>
    name == 'asyncio.sleep' || name == 'system.async_sleep';

/// An OS call's function name, positional and keyword arguments.
typedef OsCallParts = (String, List<MontyValue>, Map<String, MontyValue>);

/// [call]'s OS function name, positional and keyword arguments, as upstream
/// presents an OS call to a host (`OsFunctionCall::to_args`), host objects
/// resolved through [hosts].
///
/// Throws [FormatException] for a payload [_checkOsCall] rejects, and for a
/// `getenv` default that cannot be built.
OsCallParts osCallParts(pb.OsCall call, {required HostObjectLookup hosts}) {
  final reader = _checkOsCall(call, hosts: hosts);
  if (reader != null) {
    // The default is any value, a host object's included.
    return (
      'os.getenv',
      [MontyString(call.getenv.key), reader[call.getenv.default_2]],
      _noKwargs,
    );
  }

  return _osCalls[call.whichCall()]!(call);
}

void _validateOsCall(pb.OsCall call, HostObjectLookup hosts) {
  try {
    _checkOsCall(call, hosts: hosts);
  } on FormatException catch (e) {
    throw protocolError('invalid OS call payload: ${e.message}');
  }
}

/// Checks [call] as upstream's `os_call_from_proto` does before any host
/// code sees it: an arm is set, an `import_stubs`'s modules are each asked
/// about once, and a `getenv`'s arena is present, passes the reader's first
/// two stages and holds its default's root. Returns the `getenv` default's
/// reader, or null for any other arm.
///
/// Throws [FormatException] with upstream's message (monty-proto 1.2.0
/// `convert/os_call.rs:43-52` and `convert/os_call.rs:203-216`) for the
/// first failure.
ArenaReader? _checkOsCall(pb.OsCall call, {required HostObjectLookup hosts}) {
  final kind = call.whichCall();
  if (kind == pb.OsCall_Call.notSet) {
    throw const FormatException('missing required field OsCall.call');
  }
  if (kind == pb.OsCall_Call.importStubs) {
    _checkStubModules(call.importStubs.modules);

    return null;
  }
  if (kind == pb.OsCall_Call.getTypeHints) {
    _checkGetTypeHints(call.getTypeHints);

    return null;
  }
  if (kind != pb.OsCall_Call.getenv) return null;
  if (!call.hasValues()) {
    throw const FormatException('missing required field OsCall.values');
  }

  return ArenaReader(call.values, hosts: hosts)
    ..checkRoots([call.getenv.default_2]);
}

/// Checks [call]'s arena and every argument root in it, as upstream's
/// `into_call_args` does when the frame arrives. Returns the reader.
///
/// Throws [MontyCrashedError] ([protocolError], upstream's `invalid payload
/// from worker`) for an arena or root it rejects: the caller discards the
/// worker. A failure building the Python values is not checked here. It
/// fails the call in Python, as upstream's `wire_call_arguments` does.
ArenaReader checkCallArgs(pb.FunctionCall call, HostObjectLookup hosts) {
  final reader = ArenaReader(call.values, hosts: hosts);
  try {
    reader.checkRoots([
      ...call.args,
      for (final pair in call.kwargs) ...[pair.key, pair.value],
    ]);
  } on FormatException catch (e) {
    throw protocolError('invalid payload from worker: ${e.message}');
  }

  return reader;
}

const Map<String, MontyValue> _noKwargs = {};

/// The modules an `import_stubs` arm asks about, each of them once.
///
/// Upstream refuses a module named twice (monty-proto 1.2.0
/// `convert/os_call.rs:203-216`): a host runs one factory per name, and a
/// compromised child must not multiply that work.
void _checkStubModules(List<String> modules) {
  final seen = <String>{};
  for (final module in modules) {
    if (!seen.add(module)) {
      throw FormatException(
        'invalid value for ImportStubs.modules: module ${rustDebug(module)} '
        'is asked about twice',
      );
    }
  }
}

void _checkGetTypeHints(pb.OsCall_GetTypeHints hints) {
  switch (hints.whichTarget()) {
    case pb.OsCall_GetTypeHints_Target.function:
      return;
    case pb.OsCall_GetTypeHints_Target.classId:
      final length = hints.classId.data.length;
      if (length != 16) {
        throw FormatException(
          'invalid value for GetTypeHints.class_id: uuid must be 16 bytes, '
          'got $length',
        );
      }
    case pb.OsCall_GetTypeHints_Target.notSet:
      throw const FormatException('missing required field GetTypeHints.target');
  }
}

OsCallParts _onPath(String name, String path) =>
    (name, [_path(path)], _noKwargs);

OsCallParts _sleep(String name, double seconds) =>
    (name, [MontyFloat(seconds)], _noKwargs);

MontyValue _path(String path) => MontyPath(normalizeVirtualPath(path));

MontyValue _zoneOrNone(pb.OsCall_DateTimeNow now) => now.hasTz()
    ? MontyTimeZone(
        offsetSeconds: now.tz.offsetSeconds,
        name: now.tz.hasName() ? now.tz.name : null,
      )
    : const MontyNone();

/// Each OS call arm's name and arguments.
final Map<pb.OsCall_Call, OsCallParts Function(pb.OsCall)> _osCalls = {
  pb.OsCall_Call.exists: (c) => _onPath('Path.exists', c.exists),
  pb.OsCall_Call.isFile: (c) => _onPath('Path.is_file', c.isFile),
  pb.OsCall_Call.isDir: (c) => _onPath('Path.is_dir', c.isDir),
  pb.OsCall_Call.isSymlink: (c) => _onPath('Path.is_symlink', c.isSymlink),
  pb.OsCall_Call.readText: (c) => _onPath('Path.read_text', c.readText),
  pb.OsCall_Call.readBytes: (c) => _onPath('Path.read_bytes', c.readBytes),
  pb.OsCall_Call.stat: (c) => _onPath('Path.stat', c.stat),
  pb.OsCall_Call.iterdir: (c) => _onPath('Path.iterdir', c.iterdir),
  pb.OsCall_Call.resolve: (c) => _onPath('Path.resolve', c.resolve),
  pb.OsCall_Call.absolute: (c) => _onPath('Path.absolute', c.absolute),
  pb.OsCall_Call.unlink: (c) => _onPath('Path.unlink', c.unlink),
  pb.OsCall_Call.rmdir: (c) => _onPath('Path.rmdir', c.rmdir),
  pb.OsCall_Call.writeText: (c) => (
    'Path.write_text',
    [_path(c.writeText.path), MontyString(c.writeText.data)],
    _noKwargs,
  ),
  pb.OsCall_Call.appendText: (c) => (
    'Path.append_text',
    [_path(c.appendText.path), MontyString(c.appendText.data)],
    _noKwargs,
  ),
  pb.OsCall_Call.writeBytes: (c) => (
    'Path.write_bytes',
    [_path(c.writeBytes.path), _bytes(c.writeBytes.data)],
    _noKwargs,
  ),
  pb.OsCall_Call.appendBytes: (c) => (
    'Path.append_bytes',
    [_path(c.appendBytes.path), _bytes(c.appendBytes.data)],
    _noKwargs,
  ),
  pb.OsCall_Call.open: (c) =>
      ('open', [_path(c.open.path), MontyString(c.open.mode)], _noKwargs),
  pb.OsCall_Call.createExclusive: (c) => (
    'Path.create_exclusive',
    [_path(c.createExclusive.path), MontyString(c.createExclusive.mode)],
    {'permissions': MontyInt(c.createExclusive.permissions)},
  ),
  pb.OsCall_Call.mkdir: (c) => (
    'Path.mkdir',
    [_path(c.mkdir.path)],
    {
      'parents': MontyBool(c.mkdir.parents),
      'exist_ok': MontyBool(c.mkdir.existOk),
    },
  ),
  pb.OsCall_Call.rename: (c) =>
      ('Path.rename', [_path(c.rename.src), _path(c.rename.dst)], _noKwargs),
  pb.OsCall_Call.getEnviron: (_) => ('os.environ', const [], _noKwargs),
  pb.OsCall_Call.dateToday: (_) => ('date.today', const [], _noKwargs),
  pb.OsCall_Call.dateTimeNow: (c) =>
      ('datetime.now', [_zoneOrNone(c.dateTimeNow)], _noKwargs),
  pb.OsCall_Call.urandom: (c) =>
      ('os.urandom', [MontyInt(c.urandom.size.toInt())], _noKwargs),
  pb.OsCall_Call.time: (c) =>
      ('time.time', [MontyString(c.time.caller)], _noKwargs),
  pb.OsCall_Call.sleep: (c) => _sleep('time.sleep', c.sleep.seconds),
  pb.OsCall_Call.systemSleep: (c) =>
      _sleep('system.sleep', c.systemSleep.seconds),
  pb.OsCall_Call.asyncSleep: (c) => _sleep('asyncio.sleep', c.asyncSleep.delay),
  pb.OsCall_Call.asyncSystemSleep: (c) =>
      _sleep('system.async_sleep', c.asyncSystemSleep.delay),
  pb.OsCall_Call.import: (c) => (
    'import',
    [
      MontyString(c.import.module),
      MontyList([for (final dir in c.import.searchPath) MontyString(dir)]),
    ],
    _noKwargs,
  ),
  pb.OsCall_Call.importStubs: (c) => (
    'import_stubs',
    [
      MontyList([
        for (final module in c.importStubs.modules) MontyString(module),
      ]),
    ],
    _noKwargs,
  ),
  pb.OsCall_Call.getTypeHints: (c) => switch (c.getTypeHints.whichTarget()) {
    pb.OsCall_GetTypeHints_Target.function => (
      'typing.get_type_hints',
      [const MontyString('function'), MontyString(c.getTypeHints.function)],
      _noKwargs,
    ),
    pb.OsCall_GetTypeHints_Target.classId => (
      'typing.get_type_hints',
      [
        const MontyString('class'),
        MontyString(uuidString(c.getTypeHints.classId.data)),
      ],
      _noKwargs,
    ),
    pb.OsCall_GetTypeHints_Target.notSet => (
      'typing.get_type_hints',
      const [],
      _noKwargs,
    ),
  },
  pb.OsCall_Call.scan: (c) => (
    'Path.scan',
    [_path(c.scan.path)],
    {
      'max_depth': c.scan.hasMaxDepth()
          ? MontyInt(c.scan.maxDepth)
          : const MontyNone(),
      'follow_symlinks': MontyBool(c.scan.followSymlinks),
      'pattern': c.scan.pattern.isEmpty
          ? const MontyNone()
          : MontyList([for (final part in c.scan.pattern) MontyString(part)]),
      'case_sensitive': c.scan.hasCaseSensitive()
          ? MontyBool(c.scan.caseSensitive)
          : const MontyNone(),
      'recurse_symlinks': MontyBool(c.scan.recurseSymlinks),
    },
  ),
};

MontyBytes _bytes(List<int> data) => MontyBytes(data);

/// [path] lexically normalized as upstream's `normalize_virtual_path` does:
/// absolute, `.` dropped, `..` resolved and stopped at `/`, a relative path
/// rooted at `/`. An empty path stays empty, as `to_args` leaves it.
// host_answers_test.dart asserts the normalization cases.
// ignore: unnecessarily-public-code
String normalizeVirtualPath(String path) {
  if (path.isEmpty || _isNormalized(path)) return path;
  final out = StringBuffer();
  final parts = <String>[];
  for (final segment in path.split('/')) {
    switch (segment) {
      case '' || '.':
        break;
      case '..':
        if (parts.isNotEmpty) parts.removeLast();
      default:
        parts.add(segment);
    }
  }
  for (final part in parts) {
    out
      ..write('/')
      ..write(part);
  }

  return parts.isEmpty ? '/' : out.toString();
}

bool _isNormalized(String path) =>
    path == '/' ||
    (path.startsWith('/') &&
        !path.endsWith('/') &&
        path
            .split('/')
            .skip(1)
            .every((s) => s.isNotEmpty && s != '.' && s != '..'));

/// A `time.sleep` or `asyncio.sleep` delay as the parent waits it: cut to
/// [max]. A delay that is not a finite, non-negative number waits [max],
/// as upstream counts an invalid worker delay.
Duration _cappedSleep(double seconds, Duration max) {
  final micros = seconds.isFinite && seconds >= 0
      ? seconds * Duration.microsecondsPerSecond
      : double.infinity;

  return micros >= max.inMicroseconds
      ? max
      : Duration(microseconds: micros.round());
}

/// The host's side of one feed: its external lookup, OS handler and the
/// coroutines it has started, answering the worker's suspensions as
/// upstream's async binding does.
///
/// A host function answers with its value (a returned future is awaited
/// first). One marked with [coroutine] is awaited in place when the sandbox
/// awaits the call with nothing else to run (`allow_eager_await`), and
/// otherwise started and answered with a pending future, settled when the
/// sandbox blocks on it.
///
/// A method call or lazy attribute read on a host object goes to the
/// wrapper [objects] registered under its id. A method's future is a
/// coroutine's, as an `async def` method's coroutine is upstream.
final class HostAnswers {
  /// The answers for one feed, its host objects in [objects] (a fresh
  /// registry without one).
  ///
  /// The session's host [modules] are the ones the feeds of a session
  /// share, so a factory's result is cached across them. The mapping
  /// [externalModules] is read only when no [modules] are given: the two
  /// name one thing, and the mapping the modules hold is the one that is
  /// read.
  HostAnswers({
    // host_objects_test.dart _host omits the name lookup.
    // ignore: unnecessary-optional-parameters
    Map<String, MontyValue> externalLookup = const {},
    // host_objects_test.dart _host omits the OS handler.
    // ignore: unnecessary-optional-parameters
    OsHandler? os,
    Duration? systemSleepMax,
    // host_objects_test.dart _host omits instrumentation.
    // ignore: unnecessary-optional-parameters
    TelemetryRecorder? recorder,
    R Function<R>(R Function())? callbackScope,
    // host_answers_test.dart _stubHost and proto_session_test.dart pass maps.
    // ignore: never-passed-parameters
    Map<String, Object?>? externalModules,
    // host_answers_test.dart shares modules, host_objects_test.dart omits them.
    // ignore: unnecessary-nullable-parameters, unnecessary-optional-parameters
    HostModules? modules,
    // host_objects_test.dart supplies objects. host_answers_test.dart omits.
    // ignore: unnecessary-nullable-parameters, unnecessary-optional-parameters
    HostObjects? objects,
    List<MountDir> mount = const [],
    // host_answers_test.dart _stubHost and proto_session_test.dart inject it.
    // ignore: never-passed-parameters
    List<int>? Function(List<int>)? mountRoute,
  }) : _callbackScope = callbackScope,
       _recorder = recorder,
       _externalLookup = externalLookup,
       _os = os,
       _systemSleepMax = systemSleepMax,
       _modules =
           modules ??
           HostModules(
             externalModules: externalModules ?? HostModules._noModules,
           ),
       objects = objects ?? HostObjects(),
       _mounts = _mountsFor(mount, mountRoute);

  /// Checks mounted stub sources before a feed exposes declared modules.
  void checkMountedStubs(
    Iterable<String> modules,
    List<MountDir> mounts,
    void Function(String source, String uri, String module) check,
  ) {
    final route = _mounts.route;
    if (route == null) return;
    for (final mount in mounts) {
      final root = mount.virtualPath.replaceFirst(RegExp(r'/$'), '');
      for (final module in modules) {
        final relative = module.replaceAll('.', '/');
        for (final suffix in ['$relative.pyi', '$relative/__init__.pyi']) {
          final path = '$root/$suffix';
          final bytes = route(pb.OsCall(readText: path).writeToBuffer());
          if (bytes == null) continue;
          final reply = parseRustMessage(pb.ResumeCall(), bytes);
          if (!reply.result.hasReturnValue()) {
            continue;
          }
          final value = ArenaReader(reply.values)[reply.result.returnValue];
          if (value case MontyString(value: final source)) {
            check(
              source,
              Uri(path: path).toString(),
              module == '__main__' ? '' : module,
            );
          }
        }
      }
    }
  }

  /// The session's host objects.
  final HostObjects objects;

  /// Callback context for this checkout, absent without instrumentation.
  final TelemetryRecorder? _recorder;
  final R Function<R>(R Function())? _callbackScope;
  late final _invocations = HostInvocationScope(objects);
  bool _disposed = false;
  bool _hasDeclaredCalls = false;

  /// What names the sandbox leaves undefined resolve to: a host function
  /// ([ExternalFunction]), or any other value, converted when the name is
  /// read.
  final Map<String, MontyValue> _externalLookup;

  /// Mounts, module requests and parent-managed sleeps answer first. The
  /// handler receives the remaining OS calls. Without one, those calls are
  /// declined.
  final OsHandler? _os;

  /// The session's host modules: the mapping the host gave and the factory
  /// results cached for it.
  ///
  /// One per session, so a factory's result is cached across the session's
  /// feeds, its resets and its resumes.
  final HostModules _modules;

  /// The longest system sleep the parent waits. Null declines system sleeps.
  final Duration? _systemSleepMax;

  /// This feed's overlay and budgets, and where its OS calls go.
  final _HostAnswersMounts _mounts;

  /// Coroutines started and not yet delivered, by call id.
  final Set<int> _running = {};
  final Set<int> _declared = {};

  /// System sleeps still waiting: each one's timer and completion.
  final Set<(Timer, Completer<void>)> _sleeps = {};

  /// Settled coroutines, oldest first, not yet delivered.
  final Queue<(int, _Outcome)> _settled = Queue();

  Completer<void>? _wake;

  /// Whether a started coroutine has not been delivered yet.
  bool get _hasPending => _running.isNotEmpty || _settled.isNotEmpty;

  /// The answer to the suspension [event], as a feed gives it: a system
  /// sleep is waited by the parent. Null for an event that is no suspension
  /// this side can answer, a `ResolveFutures` with no coroutine started
  /// included.
  Future<pb.ParentRequest?> answer(pb.ChildEvent event) async => switch (event
      .whichKind()) {
    pb.ChildEvent_Kind.nameLookup => lookup(
      event.nameLookup.name,
      objectId: event.nameLookup.hasObjectId()
          ? uuidString(event.nameLookup.objectId.data)
          : null,
    ),
    pb.ChildEvent_Kind.functionCall => await call(event.functionCall),
    pb.ChildEvent_Kind.osCall => await osCall(event.osCall, parentSleeps: true),
    pb.ChildEvent_Kind.resolveFutures when _hasPending => await settle(),
    _ => null,
  };

  /// Answers the host function call [call]. One with an object id is a
  /// method call on that host object.
  ///
  /// A name carrying a dot is a module call: it is resolved through the
  /// session's host modules, never through the lookup.
  ///
  /// Throws [MontyCrashedError] ([protocolError]) for an arguments arena
  /// upstream rejects when the frame arrives, before anything else: the
  /// caller discards the worker.
  Future<pb.ParentRequest> call(pb.FunctionCall call) =>
      ClassTypeDeclarationInternal.withEagerReads(() => _hostCall(this, call));

  /// Answers a lookup of [name]: with [objectId], a lazy attribute of that
  /// host object. Otherwise [_externalLookup]'s entry. A host function
  /// resolves to a function named [name], its lookup key, which the worker
  /// calls back. A value is converted now. An absent name is undefined.
  ///
  /// A value the writer refuses throws, as [MontyRuntimeError] for one
  /// Python refuses ([encodingInput]): upstream does not answer it, and
  /// discards the checkout. The caller ends the session.
  pb.ParentRequest lookup(
    String name, {
    // host_answers_test.dart resolves host names without an object id.
    // ignore: unnecessary-optional-parameters
    String? objectId,
  }) {
    if (objectId != null) {
      return _invoke3(this, _attribute, objects, objectId, name);
    }
    final entry = _externalLookup[name];
    if (entry == null) {
      return pb.ParentRequest(
        resumeNameLookup: pb.ResumeNameLookup(undefined: pb.Unit()),
      );
    }
    final writer = ArenaWriter(objects: objects);
    final value = entry is ExternalFunction
        ? projectHostFunction(entry, name)
        : entry;
    final index = encodingInput(() => writer.add(value));

    return pb.ParentRequest(
      resumeNameLookup: pb.ResumeNameLookup(values: writer.arena, value: index),
    );
  }

  /// Answers the OS call [call]. With [parentSleeps] a system sleep is
  /// waited here, as `feedRun` waits it. Without, it goes to the handler
  /// like any other call, as a resumed snapshot's does upstream.
  ///
  /// Imports and host type hints are answered before mounts and the OS handler.
  ///
  /// Throws [MontyCrashedError] ([protocolError], upstream's `invalid OS
  /// call payload`) for a payload [_checkOsCall] rejects, before anything
  /// else: the caller discards the worker.
  Future<pb.ParentRequest> osCall(
    pb.OsCall call, {
    required bool parentSleeps,
  }) async {
    _validateOsCall(call, objects.lookup);
    if (call.whichCall() == pb.OsCall_Call.createExclusive) {
      return _failed(
        call.callId,
        const ExternalException(
          PythonException.notImplementedError,
          'create_exclusive is not supported by Dart transports',
        ),
      );
    }
    final max = _systemSleepMax;
    final slept = parentSleeps && max != null ? _systemSleep(call, max) : null;
    if (slept != null) return slept;
    final kind = call.whichCall();
    final intercepted = _interceptedAnswer(this, call, kind);
    if (intercepted != null) return intercepted;
    final mounted = _mounts.route?.call(call.writeToBuffer());
    if (mounted != null) {
      // The mount's reply holds Rust strings, so a leading U+FEFF is part
      // of the text the mount read: `fromBuffer` would drop it, and the
      // reader the frames use keeps it.
      return pb.ParentRequest(
        resumeCall: parseRustMessage(pb.ResumeCall(), mounted),
      );
    }
    final handler = _os;
    if (handler == null) return _notHandled(call.callId);
    final OsCallParts parts;
    try {
      parts = osCallParts(call, hosts: objects.lookup);
    } on Object catch (error) {
      return _failed(call.callId, error);
    }

    return _handle(call, parts, handler);
  }

  /// Waits for at least one started coroutine to settle, then answers the
  /// worker's `ResolveFutures` with every one settled by then (upstream's
  /// `wait_for_futures`). Throws [StateError] when none was started.
  Future<pb.ParentRequest> settle() async {
    if (_settled.isEmpty) {
      if (_running.isEmpty) {
        throw StateError('No pending async tasks but ResolveFutures requested');
      }
      await (_wake = Completer<void>()).future;
    }
    _checkSettledFeed(this);
    final results = <(int, _Outcome)>[];
    while (_settled.isNotEmpty) {
      final result = _settled.removeFirst();
      _declared.remove(result.$1);
      results.add(result);
    }

    return futuresRequest(
      results.map((r) => (r.$1, r.$2.result)),
      objects: objects,
    );
  }

  /// Drops the feed's mount table and ends every system sleep still waiting,
  /// so no table or timer outlives the feed (upstream drops pending tasks with
  /// the drive). A sleep the drive still awaits returns at once. One behind
  /// a pending future settles, unread.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _invocations.cancel();
    _dropDeclaredCalls(this);
    _mounts.table?.close();
    for (final (timer, done) in [..._sleeps]) {
      timer.cancel();
      if (!done.isCompleted) done.complete();
    }
    _sleeps.clear();
  }

  /// The parent's wait for a system sleep [call], capped at [max]. Null when
  /// [call] is no system sleep.
  Future<pb.ParentRequest>? _systemSleep(pb.OsCall call, Duration max) =>
      switch (call.whichCall()) {
        pb.OsCall_Call.systemSleep => _slept(
          call.callId,
          _cappedSleep(call.systemSleep.seconds, max),
        ),
        pb.OsCall_Call.asyncSystemSleep => _coroutine(
          call.callId,
          call.allowEagerAwait,
          _sleepNone(this, _cappedSleep(call.asyncSystemSleep.delay, max)),
        ),
        _ => null,
      };

  /// [handler]'s answer to [call], named and argued as [parts].
  Future<pb.ParentRequest> _handle(
    pb.OsCall call,
    OsCallParts parts,
    OsHandler handler,
  ) async {
    final (name, args, kwargs) = parts;
    final callId = call.callId;
    try {
      final answer = _invoke3(this, handler, name, args, kwargs);
      if (answer is! Future<Object?>) {
        return await _osValue(callId, answer, objects);
      }
      // For `asyncio.sleep` a future is the call's coroutine. Its value is
      // ignored: the sandbox keeps the sleep's own result.
      if (acceptsFuture(name)) {
        return await _coroutine(
          callId,
          call.allowEagerAwait,
          _undeclined(answer),
          parity: true,
        );
      }

      return await _osValue(callId, _undeclined(answer), objects);
    } on OsCallNotHandledException {
      // Only a synchronous throw lands here; a decline from a future is an
      // AsyncDecline.
      return _notHandled(callId);
    } on Object catch (error) {
      return _failed(callId, error);
    }
  }

  /// The coroutine [work], already started, answering [callId]: awaited
  /// now and delivered through `ResumeFutures` when the sandbox awaits it
  /// eagerly, else answered with a future and delivered once it settles.
  Future<pb.ParentRequest> _coroutine(
    int callId,
    bool eager,
    Future<Object?> work, {
    bool parity = false,
    bool declared = false,
  }) async {
    _hasDeclaredCalls |= declared;
    final outcome = _Outcome.of(work, parity: parity);
    _checkCoroutineStart(this, outcome, declared);
    if (eager) return _eagerCoroutineAnswer(this, callId, outcome, declared);
    _running.add(callId);
    if (declared) _declared.add(callId);
    unawaited(_settleWhenDone(callId, outcome, declared: declared));

    return _resume(callId, pb.ExtFunctionResult(future: callId));
  }

  /// Waits [duration] on a timer [dispose] can end early.
  Future<void> _wait(Duration duration) {
    final done = Completer<void>();
    final entry = (Timer(duration, done.complete), done);
    _sleeps.add(entry);

    return done.future.whenComplete(() => _sleeps.remove(entry));
  }

  /// `ResumeCall` answering [callId] with `None` once [wait] has passed.
  Future<pb.ParentRequest> _slept(int callId, Duration wait) async {
    await _wait(wait);

    return resumeValue(callId, const MontyNone(), objects: objects);
  }

  /// Queues [callId]'s [outcome] once it is known, and wakes a [settle]
  /// waiting for one.
  Future<void> _settleWhenDone(
    int callId,
    Future<_Outcome> outcome, {
    required bool declared,
  }) async {
    final settled = await outcome;
    _running.remove(callId);
    if (_disposed && declared) return;
    _settled.add((callId, settled));
    _wakeSettler(this);
  }
}

/// The session's host modules: the mapping the host gave and the factory
/// results cached for it.
///
/// The mapping is the host's own and is read live, as upstream reads
/// `external_modules`: an entry added, replaced or removed after the
/// session opened is seen by the next import or call. Valid entries are
/// [ModuleRegistration] values. This raw boundary keeps invalid protocol
/// entries representable.
///
/// A factory runs once per session: its result is cached and serves every
/// later import, call and resume. A factory that fails is not cached, so
/// the next use runs it again. A direct entry is never cached: the mapping
/// is read live, and a replaced direct registration is seen by the next
/// request.
final class HostModules {
  /// Creates the modules of [externalModules]: the very map, not a copy.
  HostModules({required this.externalModules});

  /// Checks factory results and retains their once-per-session value.
  static const Future<ModuleRegistration> Function(
    ModuleRegistration,
    void Function(ExternalModule),
  )
  prepareRegistration = _prepareRegistration;

  /// Checks live factory results before module installation.
  static const ModuleRegistration Function(
    ModuleRegistration,
    void Function(ExternalModule),
  )
  guardRegistration = _guardRegistration;

  /// Visits manual module stubs before declaration exposure.
  static const void Function(
    Map<String, Object?>,
    void Function(String, String?),
  )
  visitStubs = _visitStubs;

  /// Visits direct raw registrations before checkout exposes declarations.
  static const void Function(
    Map<String, Object?>,
    void Function(String, ExternalFunction),
  )
  visitCallables = _visitCallables;

  /// The mapping, as the host gave it.
  final Map<String, Object?> externalModules;

  /// The mapping a set of modules without one of its own holds: empty, and
  /// the same one everywhere, so a feed's own mapping is that one too.
  static const Map<String, Object?> _noModules = {};

  /// What each factory returned, by module name: only a validated result
  /// is cached, never a direct entry, a failure, an invalid result or a
  /// pending future.
  final Map<String, ExternalModule> _factoryResults = {};

  /// Forgets every factory result: the mapping stays as it is, and the
  /// factories run again when they are next needed.
  void clearFactoryResults() => _factoryResults.clear();

  /// The module [name] names, staged: the module itself, the factory's
  /// pending future, the name's absence, or the error that stopped it.
  ///
  /// The cache comes first: a factory's validated result serves every
  /// later request, whatever the mapping holds by then. A direct entry is
  /// returned as it is and never cached, so a replaced entry is seen by the
  /// next request.
  ///
  /// The name is checked when it is reached, as upstream's `check_entry`
  /// checks it: a name that is not an identifier, or one the sandbox
  /// provides itself, cannot name a host module.
  _ModuleResolution _resolve(String name) {
    final cached = _factoryResults[name];
    if (cached != null) return _ResolvedModule(cached);
    final lookup = _lookupEntry(externalModules, name);
    if (lookup case final _SettledModule resolution) return resolution;
    final entry = lookup;
    final nameError = moduleNameError(name);
    if (nameError != null) {
      return _RefusedModule(raisedException('ValueError', nameError, const {}));
    }
    if (entry is! ModuleRegistration) {
      return _RefusedModule(_invalidEntry(name, entry));
    }
    return switch (entry) {
      ModuleRegistration(_module: final ExternalModule module) =>
        _ResolvedModule(module),
      ModuleRegistration(
        _factory: final FutureOr<ExternalModule> Function() factory,
      ) =>
        _stage(name, factory),
      _ => _RefusedModule(_invalidEntry(name, entry)),
    };
  }

  /// The module [name] names, awaiting a factory's future: the module
  /// itself, the name's absence, or the error that stopped it.
  ///
  /// A factory's future is awaited here and its result installed, so the
  /// next request finds it in the cache. A failure is not cached: the next
  /// request runs the factory again.
  Future<_SettledModule> _resolveAsync(String name) async {
    final resolution = _resolve(name);

    return switch (resolution) {
      _PendingModule(_future: final future) => await _awaited(name, future),
      _ResolvedModule(_module: final module) => _ResolvedModule(module),
      _MissingModule() => const _MissingModule(),
      _RefusedModule(_error: final error) => _RefusedModule(error),
    };
  }

  /// This installs [result] for [name] and caches it for the rest of the
  /// session.
  ///
  /// A result that is not an [ExternalModule] is refused, with a
  /// `TypeError` naming the factory and the type it returned, as upstream's
  /// `install_module` raises. Nothing is cached then, and the next request
  /// runs the factory again. This check guards raw protocol entries only.
  /// Typed registrations cannot return another value. The module's attributes
  /// are not read here, so a module the sandbox cannot hold is installed.
  ExternalModule _installResult(String name, Object? result) {
    if (result is! ExternalModule) {
      throw ExternalException(
        PythonException.typeError,
        "external_modules['$name']() returned ${_resultTypeName(result)}, "
        'not an ExternalModule',
      );
    }
    _factoryResults[name] = result;

    return result;
  }

  /// The module [name] holds once the factory's [future] is awaited, or
  /// the error that stopped it.
  Future<_SettledModule> _awaited(String name, Future<Object?> future) async {
    final Object? result;
    try {
      result = await future;
    } on Object catch (error) {
      return _RefusedModule(_factoryError(error));
    }

    return _install(name, result);
  }

  /// The factory [factory]'s result for [name]: the module it built, or
  /// the error that stopped it.
  ///
  /// A factory that returns a future stages it: the future is awaited by
  /// [_resolveAsync], which installs its result. A factory that fails
  /// leaves nothing behind, so the next request runs the factory again.
  _ModuleResolution _stage(String name, Object? Function() factory) {
    final Object? result;
    try {
      result = factory();
    } on Object catch (error) {
      return _RefusedModule(_factoryError(error));
    }
    // Divergence: E-15: Module factory futures are awaited because the Dart driver is asynchronous (upstream crates/monty-python/src/external.rs:770 at 1.5.0)
    if (result is Future<Object?>) return _PendingModule(result);

    return _install(name, result);
  }

  /// The module [name] holds once [result] is installed, or the error the
  /// refusal answers with.
  _SettledModule _install(String name, Object? result) {
    try {
      return _ResolvedModule(_installResult(name, result));
    } on Object catch (error) {
      return _RefusedModule(_factoryError(error));
    }
  }
}

/// How a module name resolved: the module it holds, the factory's pending
/// future, the name's absence, or the error that stopped it.
sealed class _ModuleResolution {
  const _ModuleResolution();
}

/// A resolution that is settled: the module, the name's absence, or the
/// error that stopped it.
sealed class _SettledModule extends _ModuleResolution {
  const _SettledModule();
}

/// The module [_module] the name holds.
final class _ResolvedModule extends _SettledModule {
  /// Creates the resolution of the module [_module].
  const _ResolvedModule(this._module);

  /// The module the name holds.
  final ExternalModule _module;
}

/// The factory's [_future]: the module it will bring is not known yet.
final class _PendingModule extends _ModuleResolution {
  /// Creates the resolution of the factory's pending [_future].
  const _PendingModule(this._future);

  /// The future the factory returned.
  final Future<Object?> _future;
}

/// The name holds no entry: the request that needs it is not found.
final class _MissingModule extends _SettledModule {
  /// Creates the resolution of a name the mapping does not hold.
  const _MissingModule();
}

/// The name cannot be resolved: [_error] is the exception the request
/// answers with.
final class _RefusedModule extends _SettledModule {
  /// Creates the resolution refused with [_error].
  const _RefusedModule(this._error);

  /// The exception the request answers with.
  final pb.RaisedException _error;
}

/// The error an invalid internal map entry answers with, as upstream's
/// `check_entry` raises.
pb.RaisedException _invalidEntry(String name, Object? entry) => raisedException(
  'TypeError',
  "external_modules['$name'] must be a ModuleRegistration, "
      'not ${_entryTypeName(entry)}',
  const {},
);

/// How an invalid entry is named in the refusal from `check_entry`.
// Divergence: E-16: Invalid module entries name Dart types because Python type objects are unavailable (upstream crates/monty-python/src/external.rs:699 at 1.5.0)
String _entryTypeName(Object? entry) {
  if (entry == null) return 'Null';
  if (entry is Type) return 'the class $entry';
  if (entry is Function) return _functionEntryTypeName(entry);

  return '${entry.runtimeType}';
}

String _functionEntryTypeName(Function function) =>
    (function is Object? Function())
    ? 'a zero-argument function'
    : 'a function taking arguments';

/// The Dart type of the result [result] a factory returned, as the refusal
/// upstream's `install_module` makes names it.
// Divergence: E-16: Invalid factory results name Dart types because Python type objects are unavailable (upstream crates/monty-python/src/external.rs:242 at 1.5.0)
String _resultTypeName(Object? result) =>
    result == null ? 'Null' : '${result.runtimeType}';

/// The Python exception a module factory's failure answers with.
///
/// A factory that builds a module upstream refuses fails with the error
/// upstream's constructor raises: a `ValueError` for an attribute key it
/// refuses, a `TypeError` for a key that is not a string. Any other
/// failure keeps its own type, as [raisedFrom] converts it.
// Divergence: E-17: Factory failures use host error conversion because exceptions originate in Dart (upstream crates/monty-python/src/external.rs:228 at 1.5.0)
pb.RaisedException _factoryError(Object error) {
  try {
    if (error is ArgumentError) {
      final message = _argumentMessage(error);
      if (message != null && message.startsWith('ExternalModule attrs')) {
        final strKeys = message.startsWith(
          'ExternalModule attrs must have str keys',
        );

        return raisedException(
          strKeys ? 'TypeError' : 'ValueError',
          message,
          const {},
        );
      }
    }
  } on Object {
    // An arbitrary ArgumentError may throw while exposing its message.
    // Preserve the original error's normal protocol conversion.
    return raisedFrom(error);
  }

  return raisedFrom(error);
}

/// Answers [call] with the resolved host function [entry]: run in place when
/// synchronous, or as a coroutine when marked by [coroutine].
Future<pb.ParentRequest> _functionCall(
  HostAnswers host,
  pb.FunctionCall call,
  ArenaReader reader,
  ExternalFunction entry,
) {
  final rawFn = entry.callback;
  final declared = _declaredCoroutines[rawFn] ?? false;
  if (_disposedDeclaredCall(host, declared)) {
    return Future.error(StateError('Host feed is disposed'));
  }
  host.objects.callableReference(entry);
  // Building the argument values is inside the guarded body too: a value
  // this driver cannot carry fails the call in Python, and the worker,
  // suspended on it, still gets its answer.
  FutureOr<Object?> invoke() {
    return callHostFunctionForDispatch(
      entry,
      callArgs(call, reader),
      callKwargs(call, reader),
    );
  }

  FutureOr<Object?> callback() => _invoke(host, invoke);
  return _functionCallResult(host, call, callback, rawFn, declared);
}

/// Answers host modules before searching candidate files.
Future<pb.ParentRequest> _import(HostAnswers host, pb.OsCall call) async {
  final callId = call.callId;
  final name = call.import.module;
  final resolution = await _inCallback(
    host,
    () => host._modules._resolveAsync(name),
  );

  return switch (resolution) {
    _ResolvedModule(_module: final module) => _importValue(
      host,
      callId,
      name,
      module,
    ),
    _MissingModule() => _findImportFile(host, callId, call.import),
    _RefusedModule(_error: final error) => _resume(
      callId,
      pb.ExtFunctionResult(error: error),
    ),
  };
}

/// Answers the `import_stubs` OS call [call] from the session's host
/// modules, as upstream's `import_stubs` does (monty-python 1.2.0
/// `src/external.rs`).
///
/// The names the call carries are resolved in the order they were asked
/// for, and a factory that returns a future is staged: every factory of
/// the ask runs before any of them is awaited.
///
/// A failure ends the ask: the factories after it do not run, and the
/// results of the futures staged before it are never installed.
///
/// No failure escapes the ask as a thrown exception: a failure of the
/// resolver itself is answered with the structured error of the failure,
/// under the call's own id.
///
/// The answer is the stubs of every asked module the mapping has, its
/// public submodules included.
Future<pb.ParentRequest> _importStubs(HostAnswers host, pb.OsCall call) async {
  final callId = call.callId;
  final modules = host._modules;
  final names = call.importStubs.modules;
  final List<(String, Future<Object?>)> staged;
  final pb.RaisedException? refusal;
  try {
    (staged, refusal) = _inCallback(host, () => _stagedFutures(modules, names));
  } on Object catch (error) {
    // The resolver failed while it staged the ask: the ask ends with the
    // structured error of the failure. The futures staged before it are
    // observed, so their failure is not an unhandled error, and their
    // results are never installed.
    return _failed(callId, error);
  }
  if (refusal != null) return _raises(callId, refusal);
  final List<(String, Object?)> results;
  try {
    results = await _inCallback(host, () => _awaitedBatch(staged));
  } on Object catch (error) {
    return _raises(callId, _factoryError(error));
  }
  final failure = _installResults(modules, results);
  if (failure != null) return _raises(callId, failure);

  return _stubsAnswer(host, callId, names);
}

/// The futures of the factories that returned one, by the name they were
/// asked for, in the order they were asked for. The error a factory that
/// fails at once answers with, and null when every factory was staged.
///
/// A factory that fails at once ends the ask: the factories after it do
/// not run, and the futures staged before it are abandoned.
///
/// The resolver may itself fail while it refuses an entry: the failure is
/// thrown, and the caller answers the ask with it.
(List<(String, Future<Object?>)> staged, pb.RaisedException? refusal)
_stagedFutures(HostModules modules, List<String> names) {
  final staged = <(String, Future<Object?>)>[];
  for (final name in names) {
    switch (modules._resolve(name)) {
      case _ResolvedModule():
      case _MissingModule():
        break;
      case _PendingModule(_future: final future):
        // The future is observed, so the failure of one that is abandoned
        // is not an unhandled error; the future itself is kept, for the
        // batch to await.
        // Divergence: Abandoned module factory futures are observed instead of closed because Dart futures have no close protocol (upstream crates/monty-python/src/external.rs:363 at 1.5.0)
        future.ignore();
        staged.add((name, future));
      case _RefusedModule(_error: final error):
        return (staged, error);
    }
  }

  return (staged, null);
}

/// Installs the results of the staged futures, in the order the names were
/// asked for. The error the first result that is not a module answers with,
/// and null when every result was installed.
///
/// The results before an invalid one stay installed. The ones after it are
/// not installed at all.
pb.RaisedException? _installResults(
  HostModules modules,
  List<(String, Object?)> results,
) {
  for (final (name, result) in results) {
    try {
      modules._installResult(name, result);
    } on Object catch (error) {
      return _factoryError(error);
    }
  }

  return null;
}

/// The results of the staged futures, awaited together: the first failure
/// ends the wait, without waiting for the futures that are still pending.
///
/// Every result is paired with the name it was asked for, so the results
/// are installed in the order the names were asked for.
Future<List<(String, Object?)>> _awaitedBatch(
  List<(String, Future<Object?>)> staged,
) async {
  if (staged.isEmpty) return const [];
  final values = await Future.wait<Object?>([
    for (final (_, future) in staged) future,
  ], eagerError: true);
  final results = values.iterator;
  final pairs = <(String, Object?)>[];
  for (final (name, _) in staged) {
    results.moveNext();
    pairs.add((name, results.current));
  }

  return pairs;
}

/// The answer to a stubs ask: the stubs of the modules the names [names]
/// resolve to, in the order they were asked for.
///
/// The names are resolved through the session's host modules once more, so
/// a module a factory built for this ask is the one the answer carries.
///
/// A failure during answer construction or encoding becomes a structured
/// OS-call error. This includes unsupported source text and unreadable
/// attributes. The failure never escapes as a thrown exception.
pb.ParentRequest _stubsAnswer(
  HostAnswers host,
  int callId,
  List<String> names,
) {
  final modules = host._modules;
  final pairs = <(MontyValue, MontyValue)>[];
  try {
    for (final name in names) {
      switch (_inCallback(host, () => modules._resolve(name))) {
        case _ResolvedModule(_module: final module):
          _collectModuleStubs(name, module, pairs);
        case _MissingModule():
          break;
        case _RefusedModule(_error: final error):
          return _raises(callId, error);
        case _PendingModule(_future: final future):
          // The mapping changed under the ask: the name names a factory
          // that is pending again, and was never installed. The future is
          // observed, so the failure of one that is abandoned is not an
          // unhandled error; its result is never installed.
          future.ignore();

          return _raises(callId, _pendingFactory(name));
      }
    }

    return resumeValue(callId, MontyDict(pairs), objects: host.objects);
  } on Object catch (error) {
    return _failed(callId, error);
  }
}

/// The error a factory that is pending again answers with.
pb.RaisedException _pendingFactory(String name) => raisedException(
  'RuntimeError',
  'module factory for $name is still pending after the ask that staged it',
  const {},
);

/// The stubs of the module [module] and of its public submodules, in the
/// order they are reached: the module itself, then its public attributes,
/// in insertion order, each a submodule of its own.
///
/// The path of a module is its own path and the name of the attribute it
/// is held under, joined with a dot, as upstream's `collect_stubs` builds
/// it.
///
/// An ordinary attribute is left alone: it is not converted, and it is not
/// called. Only a submodule is walked into.
void _collectModuleStubs(
  String path,
  ExternalModule module,
  List<(MontyValue, MontyValue)> pairs,
) {
  final source = module.stubs;
  pairs.add((
    MontyString(path),
    source == null ? const MontyNone() : MontyString(source),
  ));
  for (final entry in module.copyPublicAttrs().entries) {
    final value = entry.value;
    if (value is ExternalModule) {
      _collectModuleStubs('$path.${entry.key}', value, pairs);
    }
  }
}

/// Answers imports and host type hints before mounts and the OS handler.
Future<pb.ParentRequest>? _interceptedAnswer(
  HostAnswers host,
  pb.OsCall call,
  pb.OsCall_Call kind,
) => switch (kind) {
  pb.OsCall_Call.import => _import(host, call),
  pb.OsCall_Call.importStubs => _importStubs(host, call),
  pb.OsCall_Call.getTypeHints => _typeHints(host, call),
  _ => null,
};

/// The module value the import binds: the module [module], imported as
/// [name], written into an arena of its own.
pb.ParentRequest _importValue(
  HostAnswers host,
  int callId,
  String name,
  ExternalModule module,
) {
  try {
    final writer = ArenaWriter(objects: host.objects);
    final index = addImport(writer, name, module);

    return _resume(
      callId,
      pb.ExtFunctionResult(returnValue: index),
      writer.arena,
    );
  } on Object catch (error) {
    return _importFailure(callId, error);
  }
}

/// The answer to an import that failed: the error it raised, as the Python
/// exception the worker raises in the sandbox.
///
/// This is the conversion of the module's attributes: a failure of the
/// resolution itself is answered by the resolution, as a dotted call
/// answers it.
///
/// No failure escapes: the error is converted defensively, so an error
/// whose own text cannot be read is answered without a message, as
/// upstream's `exception_arg` gives none when `str()` fails.
pb.ParentRequest _importFailure(int callId, Object error) =>
    _resume(callId, pb.ExtFunctionResult(error: _importError(error)));

/// Maps module conversion errors to Python exceptions.
pb.RaisedException _importError(Object error) =>
    _rawImportError(hostConversionError(error));

pb.RaisedException _rawImportError(Object error) {
  try {
    if (error is PythonRefusal) return raisedFrom(error);
    if (error is ArgumentError) {
      final message = _argumentMessage(error);
      if (message != null && message.startsWith('Cannot convert')) {
        return raisedException('TypeError', message, const {});
      }
    }

    return raisedFrom(error);
  } on Object {
    return raisedException('Exception', null, const {});
  }
}

/// [error]'s own message, or null when it has none or its text cannot be
/// read: a message that is not a string is read through its own
/// `toString()`, which may throw.
String? _argumentMessage(ArgumentError error) {
  final message = error.message;
  if (message == null) return null;
  if (message is String) return message;
  try {
    return '$message';
  } on Object {
    return null;
  }
}

/// Answers the dotted call [name] through the session's host modules, as
/// upstream's `callable` does (monty-python 1.2.0 `src/external.rs`: the
/// name is split at its last dot, the path before it is walked through the
/// host's modules, one public component at a time, and the leaf is the
/// attribute the module that path names holds).
///
/// The lookup is never consulted for a dotted name: a module attribute is
/// the only thing such a name can name. The first component of the path
/// names the host module, and it is resolved as an import resolves it: a
/// factory is run, and its result is cached for the rest of the session.
/// A name the modules do not hold is not found: the walk stops at the
/// first component that is missing, protected, or not a module. A leaf the
/// module holds but cannot call raises CPython's
/// `'<type>' object is not callable`.
Future<pb.ParentRequest> _moduleCall(
  HostAnswers host,
  pb.FunctionCall call,
  ArenaReader reader,
  String name,
) async {
  final dot = name.lastIndexOf('.');
  final parts = name.substring(0, dot).split('.');
  final resolution = await _inCallback(
    host,
    () => host._modules._resolveAsync(parts.firstOrNull ?? ''),
  );

  return switch (resolution) {
    _ResolvedModule(_module: final module) => _moduleLeaf(
      host,
      call,
      reader,
      name,
      module,
      parts,
    ),
    _MissingModule() => _resume(
      call.callId,
      pb.ExtFunctionResult(notFound: name),
    ),
    _RefusedModule(_error: final error) => _resume(
      call.callId,
      pb.ExtFunctionResult(error: error),
    ),
  };
}

/// The answer to the dotted call [name]: the attribute the module the path
/// names holds, called as any other host function.
///
/// The module [module] is the one the first component of the path [parts]
/// named. The components below it are walked through it, one public
/// attribute at a time.
Future<pb.ParentRequest> _moduleLeaf(
  HostAnswers host,
  pb.FunctionCall call,
  ArenaReader reader,
  String name,
  ExternalModule module,
  List<String> parts,
) async {
  final dot = name.lastIndexOf('.');
  final target = _moduleBelow(module, parts.skip(1));
  if (target == null) {
    return _resume(call.callId, pb.ExtFunctionResult(notFound: name));
  }
  final attrs = target.publicAttrs;
  final leaf = name.substring(dot + 1);
  if (!attrs.containsKey(leaf)) {
    return _resume(call.callId, pb.ExtFunctionResult(notFound: name));
  }
  return _callEntry(host, call, reader, attrs[leaf], _notCallableValue);
}

/// The module the components [rest] name below [module], or null when the
/// walk stops: a component that is missing, protected, or not a module ends
/// the walk, as upstream's `module_of` stops at the first missing
/// component.
ExternalModule? _moduleBelow(ExternalModule module, Iterable<String> rest) {
  var current = module;
  for (final part in rest) {
    final attrs = current.publicAttrs;
    if (!attrs.containsKey(part)) return null;
    final child = attrs[part];
    if (child is! ExternalModule) return null;
    current = child;
  }

  return current;
}

/// Answers a method call on the host object [call] names: refused for an
/// underscore name other than `__call__` before anything else, as
/// upstream refuses one. Then dispatched to the registered wrapper. A
/// future result is a coroutine's.
Future<pb.ParentRequest> _methodCall(
  HostAnswers host,
  pb.FunctionCall call,
  ArenaReader reader,
) async {
  final objects = host.objects;
  final FutureOr<Object?> result;
  try {
    checkHostMethodName(call.functionName);
    final id = uuidString(call.objectId.data);
    final name = call.functionName;
    final args = callArgs(call, reader);
    final kwargs = callKwargs(call, reader);
    result = _invoke4(host, objects.callMethod, id, name, args, kwargs);
  } on Object catch (error) {
    return _failed(call.callId, error);
  }
  return _methodAnswer(host, call, result);
}

Future<pb.ParentRequest> _methodAnswer(
  HostAnswers host,
  pb.FunctionCall call,
  FutureOr<Object?> result,
) {
  if (result is Future<Object?>) {
    return host._coroutine(
      call.callId,
      call.allowEagerAwait,
      result,
      parity: true,
    );
  }

  return _resumeWith(call.callId, () => result, host.objects);
}

/// A lazy attribute [name] of the host object [id]: its value, undefined
/// when it is not exposed, or the exception reading it raised.
pb.ParentRequest _attributeWithEagerReads(
  HostObjects objects,
  String id,
  String name,
) {
  pb.ResumeNameLookup answer;
  try {
    final value = objects.lookupLazyAttr(id, name);
    answer = pb.ResumeNameLookup(undefined: pb.Unit());
    if (value != null) {
      final writer = ArenaWriter(objects: objects);
      final index = writer.add(value, parity: true, convert: true);
      answer = pb.ResumeNameLookup(values: writer.arena, value: index);
    }
  } on Object catch (error) {
    answer = pb.ResumeNameLookup(error: raisedFrom(error));
  }

  return pb.ParentRequest(resumeNameLookup: answer);
}

/// A coroutine's outcome: a value or a throw.
final class _Outcome {
  const _Outcome.value(this.value, {required this.parity}) : error = null;

  const _Outcome.error(Object this.error, {required this.parity})
    : value = null;

  final Object? value;
  final Object? error;
  final bool parity;

  ExternalAnswer get result {
    if (error case final err?) {
      return ExternalAnswer.error(raisedFrom(err), parity: parity);
    }

    return ExternalAnswer.value(
      parity && value == null ? const MontyNone() : value,
      parity: parity,
    );
  }

  static Future<_Outcome> of(
    Future<Object?> work, {
    required bool parity,
  }) async {
    try {
      return _Outcome.value(await work, parity: parity);
    } on Object catch (error) {
      return _Outcome.error(error, parity: parity);
    }
  }
}

/// A settled answer as the wire carries it: a value or a raised exception.
final class ExternalAnswer {
  /// The call returned [value].
  const ExternalAnswer.value(Object? value, {bool parity = false})
    : _value = value,
      _parity = parity,
      _error = null;

  /// The call raised [error].
  const ExternalAnswer.error(pb.RaisedException error, {bool parity = false})
    : _error = error,
      _parity = parity,
      _value = null;

  /// The value, when the call returned one: a [MontyValue], a host
  /// object's wrapper included.
  final Object? _value;

  /// The exception, when the call raised one.
  final pb.RaisedException? _error;

  /// Whether [_value] is serialized under Monty 1.1.0 parity rules.
  final bool _parity;
}

/// `ResumeFutures` settling each (call id, answer) of [results], their
/// values in one arena, host objects registered in [objects]. A value the
/// writer refuses settles its future with the exception the refusal raises
/// instead ([raisedFrom]). With [strict] the refusal is thrown.
pb.ParentRequest futuresRequest(
  Iterable<(int, ExternalAnswer)> results, {
  // host_answers_test.dart serializes legacy and parity nulls without objects.
  // ignore: unnecessary-nullable-parameters, unnecessary-optional-parameters
  HostObjects? objects,
  bool strict = false,
}) {
  final writer = ArenaWriter(objects: objects);
  final out = <pb.FutureResult>[];
  for (final (callId, answer) in results) {
    writer.separate();
    out.add(
      pb.FutureResult(
        callId: callId == 0 ? null : callId,
        result: _wire(answer, writer, strict: strict),
      ),
    );
  }

  return pb.ParentRequest(
    resumeFutures: pb.ResumeFutures(results: out, values: writer.arena),
  );
}

pb.ExtFunctionResult _wire(
  ExternalAnswer answer,
  ArenaWriter writer, {
  required bool strict,
}) {
  if (answer._error case final error?) {
    return pb.ExtFunctionResult(error: error);
  }
  final value = answer._parity && answer._value == null
      ? const MontyNone()
      : answer._value;
  if (value == null) {
    return pb.ExtFunctionResult(
      error: pb.RaisedException(excType: 'RuntimeError'),
    );
  }
  return _encodedAnswer(answer, writer, value, strict: strict);
}

pb.ExtFunctionResult _encodedAnswer(
  ExternalAnswer answer,
  ArenaWriter writer,
  Object value, {
  required bool strict,
}) {
  if (strict) {
    return pb.ExtFunctionResult(
      returnValue: writer.add(
        value,
        parity: answer._parity,
        convert: answer._parity,
      ),
    );
  }
  try {
    // A refused value leaves no nodes behind in the shared arena.
    return pb.ExtFunctionResult(
      returnValue: writer.tryAdd(
        value,
        parity: answer._parity,
        convert: answer._parity,
      ),
    );
  } on Object catch (error) {
    return pb.ExtFunctionResult(error: raisedFrom(error));
  }
}

Map<String, MontyValue> _kwargs(ArenaReader reader, List<pb.NodePair> pairs) {
  final kwargs = <String, MontyValue>{};
  for (final pair in pairs) {
    final key = reader[pair.key];
    if (key is! MontyString) {
      throw FormatException(
        'a keyword argument name must be a str; the worker sent a '
        '${key.runtimeType}',
      );
    }
    kwargs[key.value] = reader[pair.value];
  }

  return kwargs;
}

/// Reads [call]'s keyword arguments through the shared [reader].
Map<String, MontyValue> callKwargs(
  pb.FunctionCall call,
  ArenaReader reader,
) => _kwargs(reader, call.kwargs);

/// Reads [call]'s positional arguments through the shared [reader].
List<MontyValue> callArgs(pb.FunctionCall call, ArenaReader reader) => [
  for (final a in call.args) reader[a],
];

Future<pb.ParentRequest> _osValue(
  int callId,
  FutureOr<Object?> value,
  HostObjects objects,
) => _resumeWith(callId, () => value, objects);

Future<pb.ParentRequest> _resumeWith(
  int callId,
  FutureOr<Object?> Function() body,
  HostObjects objects,
) async {
  final Object? value;
  try {
    value = await body();
  } on Object catch (error) {
    return _resume(callId, pb.ExtFunctionResult(error: raisedFrom(error)));
  }
  try {
    return resumeValue(
      callId,
      value ?? const MontyNone(),
      objects: objects,
      parity: true,
    );
  } on Object catch (error) {
    return _resume(callId, pb.ExtFunctionResult(error: raisedFrom(error)));
  }
}

/// [invoke]'s result as a started future. A synchronous throw is its error.
Future<Object?> _started(FutureOr<Object?> Function() invoke) =>
    Future.sync(invoke);

/// [answer]'s value. An [OsCallNotHandledException] it fails with is an
/// [AsyncDecline].
Future<Object?> _undeclined(Future<Object?> answer) async {
  try {
    return await answer;
  } on OsCallNotHandledException {
    throw const AsyncDecline();
  }
}

/// The name CPython's `'<type>' object is not callable` gives the host
/// object an [HostAnswers._externalLookup] entry stands for: the binding
/// calls the entry itself, so the name is the host type's, as upstream's
/// Python host object would have it (a `datetime.date`, a
/// `PurePosixPath`, the wrapper classes), not the sandbox's.
String _typeName(MontyValue entry) {
  if (entry case ClassInstance()) return 'ClassInstance';
  if (entry case ClassType()) return 'ClassType';
  // CPython names an exception class without its module; re.PatternError
  // is an alias of the class named `error`.
  if (entry case MontyExceptionValue(excType: 're.PatternError')) {
    return 'error';
  }
  if (entry case MontyExceptionValue(:final excType)) {
    return excType.substring(excType.lastIndexOf('.') + 1);
  }
  if (entry case MontyNamedTuple(:final typeName)) return typeName;
  return _hostTypeNames[entry.runtimeType] ?? 'object';
}

/// The host type each plain [MontyValue] stands for, by CPython name.
const Map<Type, String> _hostTypeNames = {
  MontyNone: 'NoneType',
  MontyBool: 'bool',
  MontyInt: 'int',
  MontyBigInt: 'int',
  MontyFloat: 'float',
  MontyDecimal: 'decimal.Decimal',
  MontyString: 'str',
  MontyBytes: 'bytes',
  MontyList: 'list',
  MontyTuple: 'tuple',
  MontyDict: 'dict',
  MontySet: 'set',
  MontyFrozenSet: 'frozenset',
  MontyPath: 'PurePosixPath',
  MontyDate: 'datetime.date',
  MontyDateTime: 'datetime.datetime',
  MontyTime: 'datetime.time',
  MontyTimeDelta: 'datetime.timedelta',
  MontyTimeZone: 'datetime.timezone',
  MontyEllipsis: 'ellipsis',
  MontyNotImplemented: 'NotImplementedType',
  MontyComplex: 'complex',
  MontyFileHandle: 'pydantic_monty.MontyFileHandle',
  MontyClassProxy: 'pydantic_monty.MontyClassProxy',
  MontyClassTypeProxy: 'pydantic_monty.MontyClassTypeProxy',
  MontyStdTypeProxy: 'pydantic_monty.MontyStdTypeProxy',
  ExternalModule: 'pydantic_monty.ExternalModule',
  ExternalFunction: 'object',
};

/// Returns TypeError for a host value that is not callable.
// Divergence: C-7: A builtin type called by lookup name raises TypeError because Dart cannot execute Python builtins on the host (upstream crates/monty-proto/src/python/decode.rs:138 at 1.5.0)
pb.RaisedException _notCallable(MontyValue entry) =>
    raisedException('TypeError', switch (entry) {
      MontyStdTypeProxy(kind: .type, :final name) =>
        "builtin type '$name' cannot be called from externalLookup by name; "
            'read the name first',
      _ => "'${_typeName(entry)}' object is not callable",
    }, const {});

/// The exception a call to the raw host value [entry] raises: CPython's
/// `TypeError` for a value that is not callable.
///
/// The name is the type of the value's Python counterpart, read from the
/// value's own type and not from a conversion of it, so a value the
/// conversion refuses still names its type.
// Divergence: E-13: Non-callable module leaves use counterpart or Dart type names because host values are Dart objects (upstream crates/monty-python/src/external.rs:149 at 1.5.0)
pb.RaisedException _notCallableValue(Object? entry) => raisedException(
  'TypeError',
  "'${_rawTypeName(entry)}' object is not callable",
  const {},
);

/// The CPython type name of the raw host value [value], as the binding
/// names it in `'<type>' object is not callable`: the type of the value's
/// Python counterpart, read from the value's own type, without converting
/// the value.
///
/// A value of the value family names its own type ([_typeName]). An
/// ordinary Dart value names the type it converts to. A value with no
/// Python counterpart names its Dart type, as the conversion refusal
/// does.
String _rawTypeName(Object? value) => switch (value) {
  null => 'NoneType',
  // A byte list is a list, so it is named before the list arm.
  final Uint8List _ => 'bytes',
  final BigInt _ => 'int',
  final List<Object?> _ => 'list',
  final Map<Object?, Object?> _ => 'dict',
  final Set<Object?> _ => 'set',
  final MontyValue monty => _typeName(monty),
  _ => _dartTypeNames[value.runtimeType] ?? '${value.runtimeType}',
};

/// The CPython type each plain Dart value stands for, by CPython name.
const Map<Type, String> _dartTypeNames = {
  bool: 'bool',
  int: 'int',
  double: 'float',
  String: 'str',
  DateTime: 'datetime.datetime',
};

/// `ResumeCall` declining [callId]'s OS call.
pb.ParentRequest _notHandled(int callId) =>
    _resume(callId, pb.ExtFunctionResult(notHandled: pb.Unit()));

/// `ResumeCall` raising [error] at [callId]'s call.
pb.ParentRequest _failed(int callId, Object error) =>
    _resume(callId, pb.ExtFunctionResult(error: raisedFrom(error)));

/// `ResumeCall` raising the Python exception [error] at [callId]'s call.
pb.ParentRequest _raises(int callId, pb.RaisedException error) =>
    _resume(callId, pb.ExtFunctionResult(error: error));

/// `ResumeCall` answering [callId] with [value], a [MontyValue] or a host
/// object's wrapper, registered in [objects].
pb.ParentRequest resumeValue(
  int callId,
  Object value, {
  required HostObjects objects,
  bool parity = false,
}) {
  final writer = ArenaWriter(objects: objects);
  final index = writer.add(value, parity: parity, convert: parity);

  return _resume(
    callId,
    pb.ExtFunctionResult(returnValue: index),
    writer.arena,
  );
}

/// `ResumeCall` answering [callId] with [result].
pb.ParentRequest resumeWith(int callId, pb.ExtFunctionResult result) =>
    _resume(callId, result);

pb.ParentRequest _resume(
  int callId,
  pb.ExtFunctionResult result, [
  pb.Arena? values,
]) => pb.ParentRequest(
  // A zero id is left unset, as upstream's encoder leaves a proto3 default:
  // the frame's size, which an oversized answer's error reports, then
  // matches upstream's to the byte.
  resumeCall: pb.ResumeCall(
    callId: callId == 0 ? null : callId,
    result: result,
    values: values,
  ),
);

/// All host callback entry points share the same exactly-once invoker.
R _invoke<R>(HostAnswers host, R Function() body) {
  final recorder = host._recorder;
  R recorded() => recorder == null ? body() : recorder.invoke(body);
  return _inCallback(host, recorded);
}

R _inCallback<R>(HostAnswers host, R Function() body) {
  final scope = host._callbackScope;
  return host._invocations.run(() => scope == null ? body() : scope(body));
}

R _invoke3<R, A, B, C>(
  HostAnswers host,
  R Function(A, B, C) body,
  A a,
  B b,
  C c,
) => _invoke(host, () => body(a, b, c));

R _invoke4<R, A, B, C, D>(
  HostAnswers host,
  R Function(A, B, C, D) body,
  A a,
  B b,
  C c,
  D d,
) => _invoke(host, () => body(a, b, c, d));

/// The entry [modules] holds for [name], [_MissingModule] when it holds
/// none, or the refusal raised while reading the map.
Object? _lookupEntry(Map<String, Object?> modules, String name) {
  try {
    final entry = modules[name];
    // A name the mapping does not hold is absent; a name it holds with no
    // value is an entry the host must fix, not a missing module.
    return entry == null && !modules.containsKey(name)
        ? const _MissingModule()
        : entry;
  } on Object catch (error) {
    return _RefusedModule(raisedFrom(error));
  }
}

Future<MontyValue> _sleepNone(HostAnswers host, Duration wait) async {
  await host._wait(wait);
  return const MontyNone();
}

/// Checks factory results and retains their once-per-session value.
Future<ModuleRegistration> _prepareRegistration(
  ModuleRegistration registration,
  void Function(ExternalModule) check,
) async {
  final module =
      registration._module ??
      await (registration._factory ??
          (throw StateError('Missing module factory')))();
  check(module);
  return registration._module != null
      ? registration
      : ModuleRegistration.factory(() => module);
}

/// Checks live factory results before module installation.
ModuleRegistration _guardRegistration(
  ModuleRegistration registration,
  void Function(ExternalModule) check,
) {
  final module = registration._module;
  if (module != null) {
    check(module);
    return registration;
  }
  return ModuleRegistration.factory(() async {
    final factory = registration._factory;
    if (factory == null) throw StateError('Missing module factory');
    final result = await factory();
    check(result);
    return result;
  });
}

/// Visits manual module stubs before declaration exposure.
void _visitStubs(
  Map<String, Object?> entries,
  void Function(String, String?) visit,
) {
  void walk(String path, ExternalModule module) {
    visit(path, module.stubs);
    for (final entry in module.copyAttrs().entries) {
      if (entry.value case final ExternalModule child) {
        walk('$path.${entry.key}', child);
      }
    }
  }

  for (final entry in entries.entries) {
    if (entry.value case ModuleRegistration(_module: final module?)) {
      walk(entry.key, module);
    }
  }
}

/// Visits direct raw registrations before checkout exposes declarations.
void _visitCallables(
  Map<String, Object?> entries,
  void Function(String, ExternalFunction) visit,
) {
  for (final entry in entries.entries) {
    if (entry.value case ModuleRegistration(_module: final module?)) {
      _visitModuleCallables(module, entry.key, visit);
    }
  }
}

void _visitModuleCallables(
  ExternalModule module,
  String name,
  void Function(String, ExternalFunction) visit,
) => _visitModuleAttributes(module.copyAttrs(), name, visit);

void _visitModuleAttributes(
  Map<String, Object?> attributes,
  String name,
  void Function(String, ExternalFunction) visit,
) {
  for (final entry in attributes.entries) {
    final path = '$name.${entry.key}';
    switch (entry.value) {
      case final ExternalFunction function:
        visit(path, function);
      case final ExternalModule child:
        _visitModuleCallables(child, path, visit);
    }
  }
}

Future<pb.ParentRequest> _declaredClassCall(
  HostAnswers host,
  pb.FunctionCall call,
  ArenaReader reader,
  ClassType<Object> wrapper,
) {
  host.objects.register(wrapper);
  return _functionCall(
    host,
    call,
    reader,
    ExternalFunction(
      wrapper.value.name,
      (args, kwargs) =>
          host.objects.callMethod(wrapper.id, '__call__', args, kwargs),
    ),
  );
}

Future<pb.ParentRequest> _callEntry<T>(
  HostAnswers host,
  pb.FunctionCall call,
  ArenaReader reader,
  T entry,
  pb.RaisedException Function(T) notCallable,
) async {
  if (entry case final ClassType<Object> wrapper
      when wrapper.value.type != null) {
    return _declaredClassCall(host, call, reader, wrapper);
  }
  if (entry is! ExternalFunction) {
    return _resume(
      call.callId,
      pb.ExtFunctionResult(error: notCallable(entry)),
    );
  }
  return _functionCall(host, call, reader, entry);
}

Future<pb.ParentRequest> _hostCall(
  HostAnswers host,
  pb.FunctionCall call,
) async {
  final reader = checkCallArgs(call, host.objects.lookup);
  if (call.hasObjectId()) return _methodCall(host, call, reader);
  final name = call.functionName;
  if (name.contains('.')) return _moduleCall(host, call, reader, name);
  final MontyValue? entry;
  try {
    entry = host._externalLookup[name];
  } on Object catch (error) {
    return _resume(
      call.callId,
      pb.ExtFunctionResult(error: raisedFrom(error)),
    );
  }
  if (entry == null) {
    return _resume(call.callId, pb.ExtFunctionResult(notFound: name));
  }
  return _callEntry(host, call, reader, entry, _notCallable);
}

pb.ParentRequest _attribute(HostObjects objects, String id, String name) =>
    ClassTypeDeclarationInternal.withEagerReads(
      () => _attributeWithEagerReads(objects, id, name),
    );

bool _disposedDeclaredCall(HostAnswers host, bool declared) =>
    host._disposed && declared;

void _checkSettledFeed(HostAnswers host) {
  if (host._disposed && host._hasDeclaredCalls && !host._hasPending) {
    throw StateError('Host feed is disposed');
  }
}

void _dropDeclaredCalls(HostAnswers host) {
  host._running.removeAll(host._declared);
  host._settled.removeWhere((result) => host._declared.contains(result.$1));
  host._declared.clear();
  if (!host._hasPending) _wakeSettler(host);
}

void _wakeSettler(HostAnswers host) {
  final wake = host._wake;
  host._wake = null;
  if (wake != null && !wake.isCompleted) wake.complete();
}

void _checkCoroutineStart(
  HostAnswers host,
  Future<_Outcome> outcome,
  bool declared,
) {
  if (_disposedDeclaredCall(host, declared)) {
    unawaited(outcome);
    throw StateError('Host feed is disposed');
  }
}

Future<pb.ParentRequest> _eagerCoroutineAnswer(
  HostAnswers host,
  int callId,
  Future<_Outcome> outcome,
  bool declared,
) async {
  final settled = await outcome;
  if (_disposedDeclaredCall(host, declared)) {
    throw StateError('Host feed is disposed');
  }
  return futuresRequest([(callId, settled.result)], objects: host.objects);
}

Future<pb.ParentRequest> _functionCallResult(
  HostAnswers host,
  pb.FunctionCall call,
  FutureOr<Object?> Function() callback,
  Function rawFn,
  bool declared,
) {
  if (!(_coroutines[rawFn] ?? false)) {
    return _resumeWith(call.callId, callback, host.objects);
  }
  return host._coroutine(
    call.callId,
    call.allowEagerAwait,
    _started(callback),
    parity: true,
    declared: declared,
  );
}
