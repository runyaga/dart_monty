// Harness for the published demo pages: discovery, a recording HTTP server,
// and a Chrome DevTools Protocol client.
//
// WHAT THIS EXISTS TO CATCH.
//
// `dart compile js` proves a demo COMPILES. `tool/check_pages_inputs.sh` proves
// every file the deploy copies EXISTS. Neither proves a demo RUNS, and this
// repo has already paid for the difference: async_matrix_demo.dart.js returned
// 404 on the live site while async_matrix.html returned 200, and the site sat
// stale from 2026-06-02 with every check green. A page that loads and a script
// that does not is exactly the failure GitHub Pages hides, because it keeps
// serving the last good build.
//
// So this harness serves the assembled site the way Pages does, drives a real
// headless Chrome at every published page, and fails on three things: no boot
// signal, an uncaught JS exception, or ANY same-origin request the server
// answered with 4xx/5xx.
//
// PRODUCTION-FAITHFUL: NO COOP/COEP HEADERS. GitHub Pages cannot set custom
// response headers, so a gate that sent them would be testing a configuration
// that never ships. Same reasoning as dart_monty/tool/check_pages.sh,
// which had to have them removed for that reason.
//
// THE SERVER IS THE NETWORK ORACLE, NOT CHROME. Chrome's stderr does not report
// failed subresource fetches at --v=0, and CDP's Network domain only sees the
// target it is attached to — which excludes the WASM worker that fetches
// dart_monty_native.wasm. The server sees every request from every
// context, so the 404 assertions are made against its own log.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// One HTTP request answered by a [DemoServer], as it was answered.
class ServedRequest {
  /// Records that [path] was answered with [status].
  const ServedRequest(this.status, this.path);

  /// The status code the server returned.
  final int status;

  /// The request path, without query string.
  final String path;

  /// Whether the server could not answer this request.
  bool get failed => status >= 400;

  @override
  String toString() => '$status $path';
}

/// Derives the URL path prefix (e.g. `/dart_monty/`) from
/// `PUBLIC_SITE_REPOSITORY`, matching `docs_site_hook.py`.
String demoSitePrefix() {
  final repository =
      Platform.environment['PUBLIC_SITE_REPOSITORY'] ?? 'runyaga/dart_monty';
  final valid = RegExp(r'^[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+$');
  if (!valid.hasMatch(repository)) {
    throw ArgumentError.value(
      repository,
      'PUBLIC_SITE_REPOSITORY',
      'must be OWNER/NAME',
    );
  }
  final [_, name] = repository.split('/');

  return '/$name/';
}

String _envChoice(String envKey, String fallback, List<String> allowed) {
  final value = Platform.environment[envKey] ?? fallback;
  if (!allowed.contains(value)) {
    throw ArgumentError.value(
      value,
      envKey,
      'must be ${allowed.join(' or ')}',
    );
  }

  return value;
}

/// Active demo compiler (`dart2js` or `dart2wasm`), from `DEMO_COMPILER`.
String demoCompiler() =>
    _envChoice('DEMO_COMPILER', 'dart2js', const ['dart2js', 'dart2wasm']);

/// Active demo browser (`chrome` or `firefox`), from `DEMO_BROWSER`.
String demoBrowserName() =>
    _envChoice('DEMO_BROWSER', 'chrome', const ['chrome', 'firefox']);

List<String> _uniqueStrings(List<Object?>? raw) {
  final out = <String>[];
  for (final entry in raw ?? const <Object?>[]) {
    if (entry is String && !out.contains(entry)) out.add(entry);
  }

  return out;
}

Future<ExampleRun> _runDemoExample(
  String key,
  Future<String?> Function(String expression) evaluate,
) async {
  final stopwatch = Stopwatch()..start();
  // A HUNG EXAMPLE MUST NOT HANG THE GATE. Every example observed so far
  // finishes well inside a second; 120s is the point past which "slow" and
  // "wedged" stop being worth distinguishing, and a wedged one is reported
  // as a failure with its key rather than as a dead suite.
  String? value;
  try {
    value = await evaluate('window.__montyRunExample(${jsonEncode(key)})');
  } on Object catch (e) {
    stopwatch.stop();

    return ExampleRun(
      key: key,
      ok: false,
      status: 'driver-error',
      detail: '$e',
      elapsed: stopwatch.elapsed,
    );
  }
  stopwatch.stop();
  if (value == null) {
    return ExampleRun(
      key: key,
      ok: false,
      status: 'no-verdict',
      detail: 'window.__montyRunExample returned nothing',
      elapsed: stopwatch.elapsed,
    );
  }
  final decoded = jsonDecode(value) as Map<String, dynamic>;

  return ExampleRun(
    key: key,
    ok: decoded['ok'] as bool,
    status: '${decoded['status']}',
    detail: '${decoded['detail']}',
    elapsed: stopwatch.elapsed,
  );
}

/// A static file server over the assembled demo site that RECORDS every
/// request it answers.
///
/// Deliberately hand-rolled on `dart:io` rather than pulled from a package:
/// the recording behaviour is the entire point, and it must see the requests
/// made by the WASM Worker as well as by the page.
class DemoServer {
  DemoServer._(this._server, this._root, this.prefix, this.compiler);

  /// Every request answered so far, oldest first.
  final List<ServedRequest> requests = <ServedRequest>[];

  /// URL path prefix under which the site is mounted (e.g. `/dart_monty/`).
  final String prefix;

  /// Active compiler (`dart2js` or `dart2wasm`).
  final String compiler;

  final HttpServer _server;
  final String _root;

  /// The origin pages should be loaded from, e.g. `http://127.0.0.1:53124`.
  String get origin => 'http://127.0.0.1:${_server.port}';

  static const _contentTypes = {
    '.css': 'text/css; charset=utf-8',
    '.html': 'text/html; charset=utf-8',
    '.js': 'text/javascript; charset=utf-8',
    '.json': 'application/json; charset=utf-8',
    '.map': 'application/json; charset=utf-8',
    '.mjs': 'text/javascript; charset=utf-8',
    '.svg': 'image/svg+xml',
    // REQUIRED, not cosmetic. The worker instantiates the engine with
    // WebAssembly.instantiateStreaming(), which REJECTS any response whose
    // Content-Type is not exactly application/wasm. Serving it as
    // text/plain fails the demo in a way that looks like an engine bug.
    '.wasm': 'application/wasm',
  };

  static final RegExp _dartJsTag = RegExp(
    r'''<script\b[^>]*\bsrc=["']([A-Za-z0-9_]+)\.dart\.js["'][^>]*>\s*</script>''',
    caseSensitive: false,
  );

  /// Binds a server on an ephemeral loopback port serving [root] at [prefix].
  static Future<DemoServer> bind(
    String root, {
    String? prefix,
    String? compiler,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final demo = DemoServer._(
      server,
      p.canonicalize(root),
      prefix ?? demoSitePrefix(),
      compiler ?? demoCompiler(),
    );
    unawaited(demo._accept());

    return demo;
  }

  /// Stops serving.
  Future<void> close() => _server.close(force: true);

  Future<void> _accept() async {
    await for (final request in _server) {
      // One bad request must not take the server down: Chrome cancels
      // in-flight fetches on navigation, which surfaces here as a write to a
      // closed socket. A server that dies there reports the NEXT page as
      // having 404'd everything.
      try {
        await _answer(request);
      } on Object catch (_) {
        // Already recorded; the socket is gone and there is nothing to say.
      }
    }
  }

  Future<void> _answer(HttpRequest request) async {
    final requestPath = request.uri.path;
    final inSite = requestPath.startsWith(prefix);
    final file = inSite ? _resolveSiteFile(requestPath) : null;
    final status = file != null ? HttpStatus.ok : HttpStatus.notFound;
    requests.add(ServedRequest(status, requestPath));

    final response = request.response..statusCode = status;
    if (Platform.environment['DEMO_COI_HEADERS'] == '1') {
      response.headers.set('Cross-Origin-Opener-Policy', 'same-origin');
      response.headers.set('Cross-Origin-Embedder-Policy', 'require-corp');
    }
    if (file != null) {
      await _writeFile(response, file, file.path);
    } else {
      await _writeNotFound(response, requestPath, inSite: inSite);
    }
    await response.close();
  }

  File? _resolveSiteFile(String requestPath) {
    final sitePath = requestPath.substring(prefix.length);
    final relative = sitePath.isEmpty || sitePath.endsWith('/')
        ? '${sitePath}index.html'
        : sitePath;
    final resolved = p.canonicalize(
      p.join(_root, relative.replaceFirst(RegExp('^/+'), '')),
    );
    final file = File(resolved);

    return p.isWithin(_root, resolved) && file.existsSync() ? file : null;
  }

  Future<void> _writeNotFound(
    HttpResponse response,
    String requestPath, {
    required bool inSite,
  }) async {
    final fallback = File(p.join(_root, '404.html'));
    if (inSite && requestPath.endsWith('.html') && fallback.existsSync()) {
      response.headers.set(
        HttpHeaders.contentTypeHeader,
        _contentTypes['.html'] ?? 'text/html; charset=utf-8',
      );
      await response.addStream(fallback.openRead());

      return;
    }
    response.write('404 $requestPath');
  }

  Future<void> _writeFile(
    HttpResponse response,
    File file,
    String resolved,
  ) async {
    final ext = p.extension(resolved);
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      _contentTypes[ext] ?? 'application/octet-stream',
    );
    if (ext == '.html' && compiler == 'dart2wasm') {
      final html = await file.readAsString();
      final rewritten = html.replaceAllMapped(_dartJsTag, (match) {
        final name = match.group(1);
        if (name == null) return match.group(0) ?? '';

        return '<script type="module">\n'
            "import { compileStreaming } from './$name.dart.mjs';\n"
            'try {\n'
            "  const app = await compileStreaming(fetch('$name.dart.wasm'));\n"
            '  const inst = await app.instantiate({});\n'
            '  inst.invokeMain();\n'
            '} catch (e) {\n'
            "  window.__montyDemoError = '$name (dart2wasm): ' + e;\n"
            '  console.error(e);\n'
            '}\n'
            '</script>';
      });
      response.write(rewritten);

      return;
    }
    await response.addStream(file.openRead());
  }
}

/// The outcome of running one selectable example on a demo page.
class ExampleRun {
  /// Records that [key] ran and produced [status] / [detail].
  const ExampleRun({
    required this.key,
    required this.ok,
    required this.status,
    required this.detail,
    required this.elapsed,
  });

  /// The `<option value>` that was selected.
  final String key;

  /// Whether THE PAGE rendered this run as a success.
  ///
  /// Read out of the page's own verdict — its status label and its error
  /// node — not out of the console. A demo that catches its own exception and
  /// paints it red has failed, and only the rendering knows that.
  final bool ok;

  /// The page's status label after the run, e.g. `Done` or `Error`.
  final String status;

  /// The rendered error, or the head of the rendered result.
  final String detail;

  /// How long the example took to run.
  final Duration elapsed;

  @override
  String toString() =>
      '$key: ${ok ? 'ok' : 'FAILED'} [$status] '
      '${elapsed.inMilliseconds}ms ${detail.replaceAll('\n', ' ')}';
}

/// Everything observed while one page was loaded.
class PageLoad {
  /// Records the outcome of loading [page].
  const PageLoad({
    required this.page,
    required this.url,
    required this.ready,
    required this.error,
    required this.exceptions,
    required this.consoleErrors,
    required this.elapsed,
    required this.hasExampleRunner,
    required this.exampleKeys,
    required this.examples,
  });

  /// The page path, e.g. `vfs.html`.
  final String page;

  /// The absolute URL that was loaded.
  final String url;

  /// The value of `window.__montyDemoReady`, or null if it never appeared.
  final String? ready;

  /// The value of `window.__montyDemoError`, if the demo declared failure.
  final String? error;

  /// Uncaught JS exceptions raised by the page.
  final List<String> exceptions;

  /// `console.error` calls and browser error log entries from the page.
  final List<String> consoleErrors;

  /// How long the page took to reach a signal, or to time out.
  final Duration elapsed;

  /// Whether the page exposes `window.__montyRunExample`.
  final bool hasExampleRunner;

  /// The `<option value>` keys discovered in the live DOM, in document order.
  ///
  /// DISCOVERED AT RUNTIME, never hardcoded: an example added to the page is
  /// covered by the next run, and a selector that silently stops matching
  /// produces an empty list that the suite refuses.
  final List<String> exampleKeys;

  /// One entry per example that was driven, in the order they ran.
  final List<ExampleRun> examples;

  /// A multi-line description of why this load is not a pass.
  String describe() {
    final buffer = StringBuffer()
      ..writeln('page:        $page ($url)')
      ..writeln('ready:       ${ready ?? '<never signalled>'}')
      ..writeln('demo error:  ${error ?? '<none>'}')
      ..writeln('elapsed:     ${elapsed.inMilliseconds}ms');
    for (final e in exceptions) {
      buffer.writeln('exception:   $e');
    }
    for (final e in consoleErrors) {
      buffer.writeln('console err: $e');
    }
    for (final e in examples.where((run) => !run.ok)) {
      buffer.writeln('example:     $e');
    }

    return buffer.toString();
  }
}

/// Reads a demo page's whole boot state in ONE round trip.
///
/// ONE PROBE, NOT TWO, and that is a bug fix rather than a tidy-up. The boot
/// signal and the example-runner hook are set by DIFFERENT SCRIPTS — the
/// compiled Dart bundle raises `__montyDemoReady`, the page's own trailing
/// inline script defines `__montyRunExample` — so "ready" does not imply "the
/// rest of the page has finished wiring up". Sampling them separately, and
/// treating the first sighting of `ready` as the end of the load, made the
/// harness read a half-wired page.
///
/// MEASURED, CI run 35145633046: agent.html reported `ready: agent_demo` at
/// 1295ms with `__montyRunExample` still undefined, and all 22 of its examples
/// failed as "never run" on a runner where the same page boots in ~300ms
/// locally. The page was fine. The harness looked too early.
///
/// Every `<option value>` that is not the empty placeholder is an example the
/// page offers, so this is the set the gate must run. Written as one JS
/// expression rather than assembled in Dart so that what runs in the browser
/// is readable as JavaScript.
const _bootProbeJs = '''
JSON.stringify({
  ready: window.__montyDemoReady ?? null,
  error: window.__montyDemoError ?? null,
  readyState: document.readyState,
  hasRunner: typeof window.__montyRunExample === 'function',
  keys: Array.from(document.querySelectorAll('select option[value]'))
          .map(o => o.value)
          .filter(v => v !== '')
})''';

const _referenceProbeJs =
    'JSON.stringify({ready: '
    "document.querySelector('#site-nav nav') && "
    "document.querySelector('h1,h2') ? 'reference' : null, "
    'error:null, readyState:document.readyState, '
    'hasRunner:false, keys:[]})';

const _controlsCheckJs =
    '(async () => { '
    "if (typeof window.__montyCheckControls === 'function') { "
    'const result = await window.__montyCheckControls(); '
    'if (result !== true) { '
    "throw Error('Control check returned ' + JSON.stringify(result)); "
    '} '
    "return 'ok'; } "
    "return 'absent'; })()";

const _docsSearchCheckJs = '''
(async () => {
 const input = document.querySelector('[data-md-component="search-query"]');
 if (!input) throw Error('Search input missing');
 const toggle = document.querySelector('[data-md-toggle="search"]');
 if (toggle) toggle.checked = true;
 input.focus(); input.value = 'runtime';
 input.dispatchEvent(new Event('input', {bubbles:true}));
 const until = Date.now() + 15000;
 while (!document.querySelector('[data-md-component="search-result"] a') && Date.now() < until) await new Promise(r => setTimeout(r, 100));
 if (!document.querySelector('[data-md-component="search-result"] a')) throw Error('Search returned no runtime results');
 return 'ok';
})()
''';

/// Common headless browser driver contract for [Chrome] and [Firefox].
abstract interface class DemoBrowser {
  /// Loads [url] in a fresh tab and waits for its boot signal.
  Future<PageLoad> load(
    String page,
    String url, {
    Duration timeout = const Duration(seconds: 60),
    bool reference = false,
  });

  /// Shuts the browser down and removes its profile.
  Future<void> close();

  /// Finds the executable for [browser] (`chrome` or `firefox`), or null.
  static String? locate(String browser) =>
      browser == 'firefox' ? Firefox.locate() : Chrome.locate();

  /// Launches headless [browser] (`chrome` or `firefox`) at [executable].
  static Future<DemoBrowser> launch(String browser, String executable) =>
      browser == 'firefox'
      ? Firefox.launch(executable)
      : Chrome.launch(executable);
}

/// A minimal Chrome DevTools Protocol client over `dart:io`.
///
/// WHY NOT puppeteer / node. dart_monty drives its Pages gate with
/// `node tool/pages_drive.mjs`, which needs Node >= 22 for a global WebSocket
/// — and that is a runtime this repo's CI does not otherwise install or pin.
/// `dart:io` ships a WebSocket and an HttpServer, so the whole harness runs on
/// the SDK the rest of the gate already requires. No new dependency, and
/// nothing to keep in step with a second language's toolchain.
///
/// WHY NOT chrome-devtools-mcp: it holds one shared browser profile and
/// refuses to attach when an instance is already running, which makes it
/// unusable unattended. This uses its own throwaway profile every time.
abstract class _RpcBrowser implements DemoBrowser {
  _RpcBrowser(Process process, WebSocket socket, Directory profile)
    : _process = process,
      _socket = socket,
      _profile = profile {
    _socket.listen(
      _onMessage,
      onDone: () => _closed = true,
      onError: (Object _) => _closed = true,
    );
  }

  final Process _process;
  final WebSocket _socket;
  final Directory _profile;
  final Map<int, Completer<Map<String, dynamic>>> _pending =
      <int, Completer<Map<String, dynamic>>>{};
  final StreamController<Map<String, dynamic>> _events =
      StreamController<Map<String, dynamic>>.broadcast();
  int _nextId = 0;
  bool _closed = false;

  /// Shuts the browser down and removes its profile.
  @override
  Future<void> close() async {
    await _socket.close();
    _process.kill(ProcessSignal.sigkill);
    await _process.exitCode;
    try {
      _profile.deleteSync(recursive: true);
    } on FileSystemException catch (_) {
      // A leftover temp profile is noise, not a failure.
    }
    await _events.close();
  }

  static String? _locateExecutable(String envVar, List<String> candidates) {
    final configured = Platform.environment[envVar];
    if (configured != null && configured.isNotEmpty) {
      if (File(configured).existsSync()) return configured;
    }
    for (final candidate in candidates) {
      if (candidate.startsWith('/')) {
        if (File(candidate).existsSync()) return candidate;
        continue;
      }
      final which = Process.runSync('which', [candidate]);
      if (which.exitCode == 0) {
        final found = (which.stdout as String).trim();
        if (found.isNotEmpty) return found;
      }
    }

    return null;
  }

  String? _errorFromMessage(Map<String, dynamic> message);

  Future<String?> _evaluateString(
    String targetId,
    String expression, {
    bool awaitPromise = false,
    Duration timeout = const Duration(seconds: 60),
  });

  Future<ExampleRun> _runExample(String targetId, String key) =>
      _runDemoExample(
        key,
        (expression) => _evaluateString(
          targetId,
          expression,
          awaitPromise: true,
          timeout: const Duration(seconds: 120),
        ),
      );

  void _onMessage(Object? raw) {
    if (raw is! String) return;
    final message = jsonDecode(raw) as Map<String, dynamic>;
    final id = message['id'];
    if (id is int) {
      final completer = _pending.remove(id);
      if (completer == null) return;
      final error = _errorFromMessage(message);
      if (error != null) {
        completer.completeError(StateError(error), StackTrace.current);
      } else {
        completer.complete(
          (message['result'] as Map<String, dynamic>?) ??
              const <String, dynamic>{},
        );
      }

      return;
    }
    _events.add(message);
  }
}

class Chrome extends _RpcBrowser {
  Chrome._(super.process, super.socket, super.profile);

  /// Executables to try, in order, when `CHROME_EXECUTABLE` is not set.
  static const _candidates = [
    'google-chrome-stable',
    'google-chrome',
    'chromium',
    'chromium-browser',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/Applications/Chromium.app/Contents/MacOS/Chromium',
  ];

  /// Finds a Chrome/Chromium binary, or returns null.
  ///
  /// Returning null rather than throwing is deliberate: a missing browser is a
  /// reason for the gate to SKIP VISIBLY (exit 77), never to pass quietly.
  static String? locate() =>
      _RpcBrowser._locateExecutable('CHROME_EXECUTABLE', _candidates);

  /// Launches [executable] headless with a throwaway profile and attaches.
  static Future<Chrome> launch(String executable) async {
    final profile = Directory.systemTemp.createTempSync('monty-demo-chrome-');
    final process = await Process.start(executable, [
      '--headless=new',
      '--disable-gpu',
      '--no-sandbox',
      '--disable-dev-shm-usage',
      // Ephemeral: a fixed port collides with a developer's own Chrome and
      // with a second copy of this gate. Chrome writes the port it chose
      // into DevToolsActivePort under the profile directory.
      '--remote-debugging-port=0',
      '--user-data-dir=${profile.path}',
      'about:blank',
    ]);
    // Drain both pipes. Chrome is chatty on stderr (dbus, GPU) and a full
    // pipe wedges the process with no error anywhere.
    unawaited(process.stdout.drain());
    unawaited(process.stderr.drain());

    final portFile = File(p.join(profile.path, 'DevToolsActivePort'));
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    while (DateTime.now().isBefore(deadline)) {
      if (portFile.existsSync()) {
        final lines = portFile.readAsLinesSync();
        if (lines.length >= 2 && int.tryParse(lines.first) != null) {
          final [port, browserPath, ...] = lines;
          final socket = await WebSocket.connect(
            'ws://127.0.0.1:$port$browserPath',
          );

          return Chrome._(process, socket, profile);
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    process.kill(ProcessSignal.sigkill);
    throw StateError(
      'Chrome ($executable) never wrote DevToolsActivePort under '
      '${profile.path} — it did not start.',
    );
  }

  /// Sends one CDP command and waits for its reply.
  Future<Map<String, dynamic>> send(
    String method, {
    Map<String, dynamic>? params,
    String? sessionId,
    Duration timeout = const Duration(seconds: 60),
  }) {
    if (_closed) throw StateError('CDP socket closed before $method');
    final id = ++_nextId;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    _socket.add(
      jsonEncode(<String, dynamic>{
        'id': id,
        'method': method,
        'params': params ?? const <String, dynamic>{},
        'sessionId': ?sessionId,
      }),
    );

    return completer.future.timeout(timeout).onError((error, stack) {
      Error.throwWithStackTrace(StateError('CDP $method: $error'), stack);
    });
  }

  /// Loads [url] in a fresh tab and waits for its boot signal.
  ///
  /// Waits on `window.__montyDemoReady` / `window.__montyDemoError` by polling
  /// — an explicit condition the page raises, never a fixed sleep. A demo that
  /// gets slower stays green; a demo that stops booting goes red at [timeout]
  /// with everything the browser said about it.
  @override
  Future<PageLoad> load(
    String page,
    String url, {
    Duration timeout = const Duration(seconds: 60),
    bool reference = false,
  }) async {
    final stopwatch = Stopwatch()..start();
    final created = await send(
      'Target.createTarget',
      params: <String, dynamic>{'url': 'about:blank'},
    );
    final targetId = created['targetId'] as String;
    final attached = await send(
      'Target.attachToTarget',
      params: <String, dynamic>{'targetId': targetId, 'flatten': true},
    );
    final sessionId = attached['sessionId'] as String;

    final exceptions = <String>[];
    final consoleErrors = <String>[];
    final subscription = _events.stream.listen((message) {
      if (message['sessionId'] != sessionId) return;
      final params =
          (message['params'] as Map<String, dynamic>?) ??
          const <String, dynamic>{};
      switch (message['method']) {
        case 'Runtime.exceptionThrown':
          final details =
              (params['exceptionDetails'] as Map<String, dynamic>?) ??
              const <String, dynamic>{};
          final exception = details['exception'] as Map<String, dynamic>?;
          exceptions.add(
            '${details['text']} ${exception?['description'] ?? ''}'.trim(),
          );
        case 'Runtime.consoleAPICalled':
          if (params['type'] != 'error') return;
          final args = (params['args'] as List<dynamic>? ?? const <dynamic>[])
              .map(
                (a) =>
                    (a as Map<String, dynamic>)['value'] ??
                    a['description'] ??
                    '',
              )
              .join(' ');
          consoleErrors.add('console.error: $args');
        case 'Log.entryAdded':
          final entry =
              (params['entry'] as Map<String, dynamic>?) ??
              const <String, dynamic>{};
          if (entry['level'] != 'error') return;
          // The unprompted favicon probe is noise: every browser makes it and
          // no published page references one. Zensical's optional GitHub repo
          // badge probe (api.github.com) also returns 404 on rehearsal repos
          // and 403 once multi-cell runs exhaust the unauthenticated API quota.
          final source = '${entry['url'] ?? ''}';
          if (source.endsWith('/favicon.ico')) return;
          if (source.startsWith('https://api.github.com/')) return;
          final suffix = source.isEmpty ? '' : ' ($source)';
          consoleErrors.add('log(${entry['source']}): ${entry['text']}$suffix');
      }
    });

    String? ready;
    String? error;
    var hasRunner = false;
    final exampleKeys = <String>[];
    final examples = <ExampleRun>[];
    try {
      await send('Runtime.enable', sessionId: sessionId);
      await send('Log.enable', sessionId: sessionId);
      await send('Page.enable', sessionId: sessionId);
      await send(
        'Page.navigate',
        params: <String, dynamic>{'url': url},
        sessionId: sessionId,
      );

      // WAIT FOR A COMPLETE BOOT STATE, not for the first sign of life.
      //
      // The page is ready when it has raised its signal, the document has
      // finished loading, AND — if it offers examples — the hook that runs
      // them exists. Those come from different scripts, so any one of them
      // arriving first says nothing about the others. Polling an explicit
      // condition, never a fixed sleep: a slower machine waits longer and
      // still passes; a page that never finishes wiring up fails at [timeout]
      // naming the part that is missing.
      final deadline = DateTime.now().add(timeout);
      var readyState = '<unknown>';
      while (DateTime.now().isBefore(deadline)) {
        final probe = reference
            ? jsonDecode(
                    (await _evaluateString(
                      sessionId,
                      'JSON.stringify({ready: '
                      "document.querySelector('#site-nav nav') && "
                      "document.querySelector('h1,h2') ? 'reference' : null, "
                      'error:null, readyState:document.readyState, '
                      'hasRunner:false, keys:[]})',
                    ))!,
                  )
                  as Map<String, dynamic>
            : await _probeBoot(sessionId);
        if (probe != null) {
          ready = probe['ready'] as String?;
          error = probe['error'] as String?;
          readyState = '${probe['readyState']}';
          hasRunner = probe['hasRunner'] as bool? ?? false;
          exampleKeys
            ..clear()
            ..addAll(_uniqueStrings(probe['keys'] as List<dynamic>?));
        }
        if (error != null) break;
        final wiredUp = exampleKeys.isEmpty || hasRunner;
        if (ready != null && readyState == 'complete' && wiredUp) break;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }

      // A PAGE THAT BOOTS IS NOT A PAGE THAT WORKS.
      //
      // agent.html and vfs.html each carry a dropdown of self-contained
      // examples; the page can come up clean while one of those examples is
      // broken. So once the page is wired up, every example it offers is
      // SELECTED AND RUN through the page's own UI, and the page's own
      // rendering of the outcome is what counts.
      if (ready != null && error == null && hasRunner) {
        for (final key in exampleKeys) {
          examples.add(await _runExample(sessionId, key));
        }
      }
      if (!reference && ready != null && error == null) {
        final controls = await _evaluateString(
          sessionId,
          _controlsCheckJs,
          awaitPromise: true,
          timeout: const Duration(minutes: 3),
        );
        if (controls != 'ok') {
          consoleErrors.add('Required Reset/Start assertion is absent');
        }
      }
      if (reference && page == 'documentation.html') {
        await _evaluateString(sessionId, """
(async () => {
 const input = document.querySelector('[data-md-component="search-query"]');
 if (!input) throw Error('Search input missing');
 const toggle = document.querySelector('[data-md-toggle="search"]');
 if (toggle) toggle.checked = true;
 input.focus(); input.value = 'runtime';
 input.dispatchEvent(new Event('input', {bubbles:true}));
 const until = Date.now() + 15000;
 while (!document.querySelector('[data-md-component="search-result"] a') && Date.now() < until) await new Promise(r => setTimeout(r, 100));
 if (!document.querySelector('[data-md-component="search-result"] a')) throw Error('Search returned no runtime results');
 return 'ok';
})()
""", awaitPromise: true);
      }
    } on Object catch (e) {
      error = 'Driver/control assertion: $e';
    } finally {
      final evidence = Directory('build/demo-smoke-evidence')
        ..createSync(recursive: true);
      final label = page.replaceAll(RegExp('[^a-zA-Z0-9_.-]'), '_');
      File('${evidence.path}/$label.json').writeAsStringSync(
        jsonEncode({
          'url': url,
          'ready': ready,
          'error': error,
          'console': consoleErrors,
          'exceptions': exceptions,
          'examples': [
            for (final run in examples)
              {'key': run.key, 'ok': run.ok, 'detail': run.detail},
          ],
        }),
      );
      if (ready == null ||
          error != null ||
          consoleErrors.isNotEmpty ||
          exceptions.isNotEmpty ||
          examples.any((run) => !run.ok)) {
        try {
          final screenshot = await send(
            'Page.captureScreenshot',
            sessionId: sessionId,
          );
          File(
            '${evidence.path}/$label.png',
          ).writeAsBytesSync(base64Decode(screenshot['data'] as String));
        } on Object catch (_) {
          // A destroyed target may have no image; JSON evidence still exists.
        }
      }
      // Give any error the page raised in its last instant a chance to be
      // delivered before the listener is torn down.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await subscription.cancel();
      await send(
        'Target.closeTarget',
        params: <String, dynamic>{'targetId': targetId},
      );
      stopwatch.stop();
    }

    return PageLoad(
      page: page,
      url: url,
      ready: ready,
      error: error,
      exceptions: exceptions,
      consoleErrors: consoleErrors,
      elapsed: stopwatch.elapsed,
      hasExampleRunner: hasRunner,
      exampleKeys: exampleKeys,
      examples: examples,
    );
  }

  @override
  String? _errorFromMessage(Map<String, dynamic> message) {
    final error = message['error'];

    return error == null ? null : 'CDP error: ${jsonEncode(error)}';
  }

  Future<Map<String, dynamic>?> _probeBoot(String sessionId) async {
    // A page that reloads itself (coi-serviceworker does, once, when the
    // origin is not cross-origin isolated) destroys the execution context
    // mid-probe. That is a transient, not a failure — poll again.
    try {
      final value = await _evaluateString(sessionId, _bootProbeJs);
      if (value == null) return null;

      return jsonDecode(value) as Map<String, dynamic>;
    } on Object catch (_) {
      return null;
    }
  }

  @override
  Future<String?> _evaluateString(
    String sessionId,
    String expression, {
    bool awaitPromise = false,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final result = await send(
      'Runtime.evaluate',
      params: <String, dynamic>{
        'expression': expression,
        'returnByValue': true,
        'awaitPromise': awaitPromise,
      },
      sessionId: sessionId,
      timeout: timeout,
    );
    final details = result['exceptionDetails'];
    if (details != null) {
      throw StateError('evaluate threw: ${jsonEncode(details)}');
    }

    return (result['result'] as Map<String, dynamic>?)?['value'] as String?;
  }
}

typedef _BootState = ({
  String? ready,
  String? error,
  bool hasRunner,
  List<String> keys,
});

Future<String> _waitForFirefoxBidi(
  Process process,
  String executable,
  Directory profile,
) async {
  final endpoint = Completer<String>();
  final pattern = RegExp(r'WebDriver BiDi listening on (ws://\S+)');
  process.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen(
    (line) {
      final url = pattern.firstMatch(line)?.group(1);
      if (url != null && !endpoint.isCompleted) {
        endpoint.complete(url);
      }
    },
  );
  try {
    return await endpoint.future.timeout(const Duration(seconds: 60));
  } on Object {
    process.kill(ProcessSignal.sigkill);
    throw StateError(
      'Firefox ($executable) never announced WebDriver BiDi under '
      '${profile.path}.',
    );
  }
}

/// A minimal Firefox WebDriver BiDi client over `dart:io`.
///
/// Drives headless Firefox directly through `--remote-debugging-port 0` with
/// no geckodriver or Node dependency, matching [Chrome]'s throwaway-profile
/// contract.
class Firefox extends _RpcBrowser {
  Firefox._(super.process, super.socket, super.profile);

  static const _candidates = [
    'firefox',
    '/Applications/Firefox.app/Contents/MacOS/firefox',
  ];

  static const _BootState _emptyBoot = (
    ready: null,
    error: null,
    hasRunner: false,
    keys: <String>[],
  );

  /// Finds a Firefox binary, or returns null.
  static String? locate() =>
      _RpcBrowser._locateExecutable('FIREFOX_EXECUTABLE', _candidates);

  /// Launches headless Firefox with a throwaway profile and opens BiDi session.
  static Future<Firefox> launch(String executable) async {
    final profile = Directory.systemTemp.createTempSync('monty-demo-firefox-');
    final process = await Process.start(executable, [
      '--headless',
      '--no-remote',
      '--profile',
      profile.path,
      '--remote-debugging-port',
      '0',
      'about:blank',
    ]);
    unawaited(process.stdout.drain());
    final wsUrl = await _waitForFirefoxBidi(process, executable, profile);
    final socket = await WebSocket.connect('$wsUrl/session');
    final firefox = Firefox._(process, socket, profile);
    await firefox._send('session.new', {
      'capabilities': <String, dynamic>{'acceptInsecureCerts': true},
    });
    await firefox._send('session.subscribe', {
      'events': ['log.entryAdded'],
    });

    return firefox;
  }

  @override
  Future<PageLoad> load(
    String page,
    String url, {
    Duration timeout = const Duration(seconds: 60),
    bool reference = false,
  }) async {
    final stopwatch = Stopwatch()..start();
    final created = await _send('browsingContext.create', {'type': 'tab'});
    final contextId = created['context'] as String;
    final exceptions = <String>[];
    final consoleErrors = <String>[];
    final subscription = _listenLogs(contextId, exceptions, consoleErrors);
    final examples = <ExampleRun>[];
    final boot = await _driveTab(
      contextId,
      (page: page, url: url, timeout: timeout, reference: reference),
      examples: examples,
      consoleErrors: consoleErrors,
    );
    final result = PageLoad(
      page: page,
      url: url,
      ready: boot.ready,
      error: boot.error,
      exceptions: exceptions,
      consoleErrors: consoleErrors,
      elapsed: stopwatch.elapsed,
      hasExampleRunner: boot.hasRunner,
      exampleKeys: boot.keys,
      examples: examples,
    );
    await _finishLoad(contextId, result, subscription, stopwatch);

    return result;
  }

  @override
  String? _errorFromMessage(Map<String, dynamic> message) =>
      message['type'] == 'error' ? 'BiDi error: ${jsonEncode(message)}' : null;

  Future<Map<String, dynamic>> _send(
    String method,
    Map<String, dynamic> params, {
    Duration timeout = const Duration(seconds: 60),
  }) {
    if (_closed) throw StateError('BiDi socket closed before $method');
    final id = ++_nextId;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    _socket.add(
      jsonEncode(<String, dynamic>{
        'id': id,
        'method': method,
        'params': params,
      }),
    );

    return completer.future.timeout(timeout).onError((error, stack) {
      Error.throwWithStackTrace(StateError('BiDi $method: $error'), stack);
    });
  }

  Future<void> _runPageChecks({
    required String contextId,
    required String page,
    required bool reference,
    required _BootState boot,
    required List<ExampleRun> examples,
    required List<String> consoleErrors,
  }) async {
    final ok = boot.ready != null && boot.error == null;
    if (ok && boot.hasRunner) {
      for (final key in boot.keys) {
        examples.add(await _runExample(contextId, key));
      }
    }
    if (ok && !reference) {
      await _checkControls(contextId, consoleErrors);
    }
    if (reference && page == 'documentation.html') {
      await _evaluateString(
        contextId,
        _docsSearchCheckJs,
        awaitPromise: true,
      );
    }
  }

  Future<void> _checkControls(
    String contextId,
    List<String> consoleErrors,
  ) async {
    final controls = await _evaluateString(
      contextId,
      _controlsCheckJs,
      awaitPromise: true,
      timeout: const Duration(minutes: 3),
    );
    if (controls != 'ok') {
      consoleErrors.add('Required Reset/Start assertion is absent');
    }
  }

  Future<_BootState> _driveTab(
    String contextId,
    ({String page, String url, Duration timeout, bool reference}) request, {
    required List<ExampleRun> examples,
    required List<String> consoleErrors,
  }) async {
    var boot = _emptyBoot;
    try {
      await _send('browsingContext.navigate', {
        'context': contextId,
        'url': request.url,
        'wait': 'none',
      });
      boot = await _pollBoot(contextId, request.reference, request.timeout);
      await _runPageChecks(
        contextId: contextId,
        page: request.page,
        reference: request.reference,
        boot: boot,
        examples: examples,
        consoleErrors: consoleErrors,
      );
    } on Object catch (e) {
      return (
        ready: boot.ready,
        error: 'Driver/control assertion: $e',
        hasRunner: boot.hasRunner,
        keys: boot.keys,
      );
    }

    return boot;
  }

  Future<void> _finishLoad(
    String contextId,
    PageLoad load,
    StreamSubscription<Map<String, dynamic>> subscription,
    Stopwatch stopwatch,
  ) async {
    await _recordEvidence(contextId, load);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await subscription.cancel();
    await _send('browsingContext.close', {'context': contextId});
    stopwatch.stop();
  }

  StreamSubscription<Map<String, dynamic>> _listenLogs(
    String contextId,
    List<String> exceptions,
    List<String> consoleErrors,
  ) => _events.stream.listen((message) {
    if (message['method'] != 'log.entryAdded') return;
    final params =
        (message['params'] as Map<String, dynamic>?) ??
        const <String, dynamic>{};
    final source = params['source'] as Map<String, dynamic>?;
    if (source?['context'] != contextId) return;
    final text = '${params['text'] ?? ''}';
    if (text.contains('/favicon.ico')) return;
    if (params['type'] == 'javascript') {
      exceptions.add(text);
    } else if (params['level'] == 'error') {
      consoleErrors.add('console.error: $text');
    }
  });

  Future<({String? ready, String? error, bool hasRunner, List<String> keys})>
  _pollBoot(String contextId, bool reference, Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    String? ready;
    String? error;
    var hasRunner = false;
    final keys = <String>[];
    while (DateTime.now().isBefore(deadline)) {
      final probe = await _probeOnce(contextId, reference);
      if (probe != null) {
        ready = probe['ready'] as String?;
        error = probe['error'] as String?;
        hasRunner = probe['hasRunner'] as bool? ?? false;
        keys
          ..clear()
          ..addAll(_uniqueStrings(probe['keys'] as List<Object?>?));
        final readyState = '${probe['readyState']}';
        if (error != null) break;
        if (ready != null &&
            readyState == 'complete' &&
            (keys.isEmpty || hasRunner)) {
          break;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    return (ready: ready, error: error, hasRunner: hasRunner, keys: keys);
  }

  Future<Map<String, dynamic>?> _probeOnce(
    String contextId,
    bool reference,
  ) async {
    try {
      final raw = await _evaluateString(
        contextId,
        reference ? _referenceProbeJs : _bootProbeJs,
      );
      if (raw == null) return null;

      return jsonDecode(raw) as Map<String, dynamic>;
    } on Object catch (_) {
      return null;
    }
  }

  @override
  Future<String?> _evaluateString(
    String contextId,
    String expression, {
    bool awaitPromise = false,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final result = await _send('script.evaluate', {
      'expression': expression,
      'target': {'context': contextId},
      'awaitPromise': awaitPromise,
      'resultOwnership': 'none',
    }, timeout: timeout);
    if (result['type'] == 'exception') {
      throw StateError('evaluate threw: ${jsonEncode(result)}');
    }
    final remote = result['result'] as Map<String, dynamic>?;

    return remote?['value'] as String?;
  }

  Future<void> _recordEvidence(String contextId, PageLoad load) async {
    final evidence = Directory('build/demo-smoke-evidence')
      ..createSync(recursive: true);
    final label =
        'firefox_${load.page.replaceAll(RegExp('[^a-zA-Z0-9_.-]'), '_')}';
    File('${evidence.path}/$label.json').writeAsStringSync(
      jsonEncode({
        'url': load.url,
        'ready': load.ready,
        'error': load.error,
        'console': load.consoleErrors,
        'exceptions': load.exceptions,
        'examples': [
          for (final run in load.examples)
            {'key': run.key, 'ok': run.ok, 'detail': run.detail},
        ],
      }),
    );
    if (load.ready == null ||
        load.error != null ||
        load.consoleErrors.isNotEmpty ||
        load.exceptions.isNotEmpty ||
        load.examples.any((run) => !run.ok)) {
      try {
        final shot = await _send('browsingContext.captureScreenshot', {
          'context': contextId,
        });
        File(
          '${evidence.path}/$label.png',
        ).writeAsBytesSync(base64Decode(shot['data'] as String));
      } on Object catch (_) {}
    }
  }
}

/// Lists the tracked files matching [pattern], refusing an empty match.
///
/// DISCOVERED, NOT ENUMERATED — the same rule as
/// `tool/check_page_versions.sh`, and for the same reason: its predecessor
/// listed two files by name and so could not see that seven of the eight
/// published pages were unversioned. A gate whose subject list is hand-written
/// stops covering the thing it names the moment someone adds a file.
///
/// A glob that matches nothing is a FAILURE, never an empty pass: that is how
/// a rename turns a gate into a no-op that still reports success.
List<String> trackedFiles(String pattern) {
  final directory = Directory(p.dirname(pattern));
  final suffix = p.basename(pattern).replaceFirst('*', '');
  final files =
      directory
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith(suffix))
          .map((f) => f.path)
          .toList()
        ..sort();
  if (files.isEmpty) throw StateError('No files match $pattern');

  return files;
}

/// The `*.dart.js` bundles a published page loads, in document order.
///
/// This is what ties the two discovered sets together: every entrypoint under
/// `example/web/bin/` must be named by at least one page, or it is a demo that
/// only ever gets compiled and never gets run — which is the state all seven
/// were in before this gate existed.
List<String> scriptsLoadedBy(String pageFile) {
  final html = File(pageFile).readAsStringSync();

  return RegExp(
    r'''src=["']([A-Za-z0-9_]+\.dart\.js)["']''',
  ).allMatches(html).map((m) => m.group(1)!).toSet().toList()..sort();
}

/// The example keys a published page declares in its source, in document
/// order and de-duplicated.
///
/// Parsed statically so the SUITE SHAPE is known before a browser starts: one
/// test per example, and a floor that rises the moment an example is added.
/// The page-boot test cross-checks this against what the live DOM offers, so
/// the two can never drift apart silently.
///
/// The empty placeholder option (`<option value="">Load example...</option>`)
/// is not an example and is excluded.
List<String> exampleKeysIn(String pageFile) =>
    exampleKeysInHtml(File(pageFile).readAsStringSync());

/// [exampleKeysIn] over an in-memory document.
///
/// SCRIPT AND COMMENT BODIES ARE STRIPPED FIRST, and that is not a nicety.
/// Measured while falsifying this gate: a `<option value="brandnew">` written
/// inside a JS COMMENT in vfs.html and agent.html — documentation of this very
/// check — was counted as two real examples, and the floor rose to 32 for a
/// page set that offers 30. A parser that reads markup out of a comment
/// invents subjects that cannot be run.
///
/// The live-DOM discovery in the harness is the authority; this static parse
/// exists so the suite shape is known before a browser starts, and the two are
/// asserted equal, so any remaining disagreement fails rather than guesses.
List<String> exampleKeysInHtml(String html) {
  final markup = html
      .replaceAll(
        RegExp(
          r'<script\b[^>]*>.*?</script>',
          dotAll: true,
          caseSensitive: false,
        ),
        '',
      )
      .replaceAll(RegExp('<!--.*?-->', dotAll: true), '');
  final keys = <String>[];
  for (final match in RegExp(
    r'''<option[^>]*\svalue=["']([^"']*)["']''',
  ).allMatches(markup)) {
    final key = match.group(1)!;
    if (key.isEmpty || keys.contains(key)) continue;
    keys.add(key);
  }

  return keys;
}
