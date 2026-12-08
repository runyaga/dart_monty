/// The browser [MontyChannel]: one Web Worker per channel, every Worker
/// instantiating one `WebAssembly.Module` the page compiled once.
///
/// The Worker is `lib/assets/dart_monty_worker.js`, running
/// `lib/assets/dart_monty_worker.wasm`. Turn semantics live in
/// [WorkerConnection]; this file only binds them to `dart:js_interop`.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_channel.dart';
import 'package:dart_monty/src/transport/telemetry/telemetry_recorder.dart';
import 'package:dart_monty/src/transport/worker_connection.dart';

/// A [MontyChannel] over one Web Worker.
final class WorkerChannel extends _WorkerConnectionView
    implements ChannelReleaseEvidence, TelemetryChannel {
  WorkerChannel._(this._worker, super._connection) {
    _released.future.ignore();
  }

  final _Worker _worker;
  final _released = Completer<void>();

  @override
  TelemetryRecorder? get recorder => _connection.recorder;

  @override
  set recorder(TelemetryRecorder? value) => _connection.recorder = value;

  @override
  int? get telemetryPid => _connection.telemetryPid;

  @override
  bool get isAlive => _connection.isAlive;

  /// Starts a Worker from [workerUrl], posts it [cache]'s module and waits
  /// for it to instantiate and run the JSPI probe.
  ///
  /// [forceNoJspi] skips the probe, so the Worker dispatches directly; tests
  /// use it to keep the fallback path green on a browser with JSPI.
  ///
  /// When [cancelled] completes before the Worker greets, the Worker is
  /// terminated and the spawn fails with [CrashCause.killed]: a Worker that
  /// loads but never answers would otherwise wait forever.
  ///
  /// Throws [MontyCrashedError] if the module cannot be fetched or compiled
  /// or the browser refuses the Worker ([CrashCause.spawn]), if the Worker
  /// cannot start ([CrashCause.vanished]), or if it speaks another protocol
  /// version ([CrashCause.fatal]).
  static Future<WorkerChannel> spawn(
    WasmModuleCache cache, {
    required String workerUrl,
    required Future<void> cancelled,
    required bool forceNoJspi,
  }) async {
    // A cancel that lands after this is handled at the greeting below.
    final module = await _moduleUnlessCancelled(cache, cancelled);
    final worker = _newWorker(workerUrl);
    final hello = Completer<WorkerMessage>();
    void first(WorkerMessage m) {
      if (!hello.isCompleted) hello.complete(m);
    }

    unawaited(_abandonOnCancel(cancelled, worker, hello));
    worker
      ..onmessage = ((_MessageEvent e) => first(_read(e))).toJS
      ..onerror = ((_ErrorEvent e) => first(
        workerFailure(e.message ?? 'Worker $workerUrl failed to load'),
      )).toJS
      ..postMessage(_Start(module: module, noJspi: forceNoJspi));
    final connection = _accept(_WorkerPort(worker), await hello.future);
    worker
      ..onmessage = ((_MessageEvent e) => connection.onMessage(_read(e))).toJS
      ..onerror = ((_ErrorEvent e) {
        e.preventDefault();
        connection.onWorkerError(e.message ?? 'Worker error');
      }).toJS;

    return WorkerChannel._(worker, connection);
  }

  /// Whether `dmw_dispatch` runs under JSPI. The probe's result, exposed for
  /// tests and the browser gate.
  // corpus_worker_web_test.dart reads the negotiated dispatch mode.
  // ignore: unnecessarily-public-code
  bool get jspi => _connection.jspi;

  /// `dmw_protocol_version()`, already checked against the driver's.
  // corpus_worker_web_test.dart reads the negotiated protocol.
  // ignore: unnecessarily-public-code
  int get protocol => _connection.protocol;

  @override
  Future<pb.ChildEvent> turn(
    pb.ParentRequest request, {
    PrintHandler? onPrint,
  }) => _connection.turn(request, onPrint: onPrint);

  @override
  Future<void> close({Duration? timeout}) => _closeWorkerChannel(this, timeout);

  @override
  Future<void> get resourceRelease => _released.future;

  @override
  void kill() => _killWorkerChannel(this);
}

abstract class _WorkerConnectionView {
  _WorkerConnectionView(this._connection);

  final WorkerConnection _connection;

  /// Print bytes received separately and not yet acknowledged.
  ///
  /// Zero for the shipped worker, which posts prints in the turn batch.
  // worker_channel_web_test.dart reads it after each turn.
  // ignore: unnecessarily-public-code
  int get pendingPrintBytes => _connection.pendingPrintBytes;
}

extension on WorkerChannel {
  void _detach() {
    _worker
      ..onmessage = null
      ..onerror = null;
  }
}

/// [cache]'s module, unless [cancelled] completes first: then
/// [MontyCrashedError] ([CrashCause.killed]).
Future<JSObject> _moduleUnlessCancelled(
  WasmModuleCache cache,
  Future<void> cancelled,
) async {
  final module = await Future.any([cache.module, _nullOnceDone(cancelled)]);

  return module ?? (throw _cancelledError());
}

/// Null once [done] completes: the cancel's side of a race with the module.
Future<JSObject?> _nullOnceDone(Future<void> done) async {
  await done;

  return null;
}

/// Terminates [worker] and fails [hello] if [cancelled] completes before
/// the Worker greets.
Future<void> _abandonOnCancel(
  Future<void> cancelled,
  _Worker worker,
  Completer<WorkerMessage> hello,
) async {
  await cancelled;
  if (hello.isCompleted) return;
  worker
    ..onmessage = null
    ..onerror = null
    ..terminate();
  hello.completeError(_cancelledError(), StackTrace.current);
}

/// The connection for a Worker that greeted with [hello]: the default
/// version window and the default close grace.
WorkerConnection _accept(WorkerPort port, WorkerMessage hello) =>
    WorkerConnection.accept(
      port,
      hello,
      // The channel serves the default version window.
      expectedProtocol: null,
      closeGrace: workerCloseGrace,
    );

/// Whether [url] serves something other than an HTML page: a dev server
/// that answers unknown paths with index.html must not count as having it.
Future<bool> workerScriptServed(String url) async {
  try {
    final response = await _fetch(url.toJS).toDart;
    final type = response.headers.get('content-type'.toJS)?.toDart ?? '';

    return response.ok && !type.startsWith('text/html');
  } on Object {
    return false;
  }
}

MontyCrashedError _cancelledError() => crashedError(
  CrashCause.killed,
  detail: 'the Worker start was cancelled',
);

/// The page-lifetime compiled module: fetched and compiled once, lazily, then
/// posted to every Worker [WorkerChannel.spawn] starts.
final class WasmModuleCache {
  /// Creates a cache for the module at [wasmUrl], resolved against the page.
  WasmModuleCache(this.wasmUrl)
    : _module = OnceAsync(() => _compileModule(wasmUrl));

  /// Where the module is fetched from.
  // worker_channel_web_test.dart creates a second cache for this URL.
  // ignore: unnecessarily-public-code
  final String wasmUrl;

  final OnceAsync<JSObject> _module;

  /// The compiled `WebAssembly.Module`. A failed compile is not cached, so a
  /// later call retries.
  // browser_records_test.dart passes the compiled module to its worker.
  // ignore: unnecessarily-public-code
  Future<JSObject> get module => _module.value;

  /// How many times the module was compiled: 1 once [module] has completed.
  // worker_channel_web_test.dart checks shared compilation and failed retries.
  // ignore: unnecessarily-public-code
  int get compileCount => _module.runs;
}

/// A Worker running the script at [url]; a spawn failure ([spawnError]) when
/// the browser refuses it (a script from another origin, say).
_Worker _newWorker(String url) {
  try {
    return _Worker(url.toJS);
  } on Object catch (error) {
    throw spawnError('Worker $url: $error');
  }
}

/// Fetches and compiles the module at [wasmUrl].
///
/// Throws a spawn failure ([spawnError]) when the fetch is rejected or
/// answered with an error status, or the bytes do not compile.
Future<JSObject> _compileModule(String wasmUrl) async {
  final _Response response;
  try {
    response = await _fetch(wasmUrl.toJS).toDart;
  } on Object catch (error) {
    throw spawnError('fetch $wasmUrl: $error');
  }
  if (!response.ok) {
    throw spawnError(_fetchFailure(wasmUrl, response.status));
  }
  try {
    return await _compile(response);
  } on Object catch (error) {
    throw spawnError('compile $wasmUrl: $error');
  }
}

/// The spawn failure message for an error [status] from fetching [wasmUrl].
String _fetchFailure(String wasmUrl, int status) => status == 404
    ? 'fetch $wasmUrl: HTTP 404. The WebAssembly worker is missing. '
          'The pub.dev package includes it. With a path dependency, put '
          'dart_monty_worker.wasm from the GitHub release in lib/assets/ or '
          'build it with tool/build_worker_wasm.sh. With a git dependency, '
          'serve dart_monty_worker.js and dart_monty_worker.wasm from one '
          'directory and pass its URL as workerLocation.'
    : 'fetch $wasmUrl: HTTP $status';

/// [response]'s module, streamed when it is labelled as wasm.
Future<JSObject> _compile(_Response response) async {
  final type = response.headers.get('content-type'.toJS)?.toDart ?? '';
  // compileStreaming refuses any other MIME type; a server that labels the
  // module wrongly still gets a (non-streaming) compile.
  if (type.startsWith('application/wasm')) {
    return _compileStreaming(response).toDart;
  }
  final buffer = await response.arrayBuffer().toDart;

  return _compileBytes(buffer).toDart;
}

final class _WorkerPort extends _WorkerAcknowledgement implements WorkerPort {
  const _WorkerPort(super._worker);

  @override
  void post(Uint8List frame) {
    // Copied, not transferred: dart2wasm's `toJS` copies anyway, and a
    // request frame is small next to the turn it starts.
    _worker.postMessage(frame.toJS);
  }

  @override
  void terminate() => _worker.terminate();
}

abstract class _WorkerAcknowledgement {
  const _WorkerAcknowledgement(this._worker);

  final _Worker _worker;

  void acknowledge(int bytes) => _worker.postMessage(_Ack(ack: bytes));
}

extension type const _Ack._(JSObject _) implements JSObject {
  external factory _Ack({int ack});
}

@JS('fetch')
external JSPromise<_Response> _fetch(JSString url);

@JS('WebAssembly.compileStreaming')
external JSPromise<JSObject> _compileStreaming(_Response source);

@JS('WebAssembly.compile')
external JSPromise<JSObject> _compileBytes(JSArrayBuffer bytes);

extension type const _Response._(JSObject _) implements JSObject {
  external bool get ok;
  external int get status;
  external _Headers get headers;
  external JSPromise<JSArrayBuffer> arrayBuffer();
}

extension type const _Headers._(JSObject _) implements JSObject {
  external JSString? get(JSString name);
}

@JS('Worker')
extension type const _Worker._(JSObject _) implements JSObject {
  external factory _Worker(JSString url);
  external void postMessage(JSAny? message);
  external void terminate();
  external JSFunction? get onmessage;
  external set onmessage(JSFunction? handler);
  external JSFunction? get onerror;
  external set onerror(JSFunction? handler);
}

extension type const _MessageEvent._(JSObject _) implements JSObject {
  external _Reply? get data;
}

/// A Worker message as Dart values.
WorkerMessage _read(_MessageEvent e) {
  final reply = e.data;

  return reply == null ? _emptyWorkerMessage : _readReply(reply);
}

const WorkerMessage _emptyWorkerMessage = (
  ready: null,
  error: null,
  jspi: null,
  protocol: null,
  events: null,
  outcome: null,
  trap: null,
  stderr: null,
  print: null,
);

WorkerMessage _readReply(_Reply reply) => (
  ready: reply.ready,
  error: reply.error,
  jspi: reply.jspi,
  protocol: reply.protocol,
  events: reply.events?.toDart,
  outcome: reply.outcome,
  trap: reply.trap,
  stderr: reply.stderr,
  print: reply.print?.toDart,
);

/// An `ErrorEvent`, or the plain `Event` a Worker that failed to load fires,
/// which has no `message`.
extension type const _ErrorEvent._(JSObject _) implements JSObject {
  external String? get message;
  external void preventDefault();
}

extension type const _Start._(JSObject _) implements JSObject {
  external factory _Start({JSObject module, bool noJspi});
}

/// Any message the Worker posts; see the protocol in the Worker script.
extension type const _Reply._(JSObject _) implements JSObject {
  external bool? get ready;
  external bool? get jspi;
  external int? get protocol;
  external String? get error;
  external JSUint8Array? get events;
  external int? get outcome;
  external String? get trap;
  external String? get stderr;
  external JSUint8Array? get print;
}

Future<void> _closeWorkerConnection(
  WorkerChannel channel,
  Duration? timeout,
) async {
  final cleanup = channel._connection.close();
  if (timeout == null) {
    await cleanup;
  } else {
    await cleanup.timeout(timeout, onTimeout: channel.kill);
  }
}

Future<void> _closeWorkerChannel(
  WorkerChannel channel,
  Duration? timeout,
) async {
  try {
    await _closeWorkerConnection(channel, timeout);
    _confirmWorkerRelease(channel);
  } on Object catch (error, stack) {
    _failWorkerRelease(channel, error, stack);
    rethrow;
  }
}

void _killWorkerChannel(WorkerChannel channel) {
  try {
    channel._connection.kill();
    _confirmWorkerRelease(channel);
  } on Object catch (error, stack) {
    _failWorkerRelease(channel, error, stack);
    rethrow;
  }
}

void _confirmWorkerRelease(WorkerChannel channel) {
  channel._detach();
  if (!channel._released.isCompleted) channel._released.complete();
}

void _failWorkerRelease(WorkerChannel channel, Object error, StackTrace stack) {
  if (!channel._released.isCompleted) {
    channel._released.completeError(error, stack);
  }
}
