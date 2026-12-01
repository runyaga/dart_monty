@Tags(['example'])
@TestOn('vm')
@Timeout(Duration(minutes: 4))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../legacy/dart_monty/integration/demo_harness.dart';

void main() {
  test('web runner serves workers and executes Python', () async {
    final executable = Chrome.locate();
    if (executable == null) {
      fail('Chrome is required for the public web runner smoke');
    }
    final reservation = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final port = reservation.port;
    await reservation.close();
    final output = <String>[];
    final runnerEnvironment = Map<String, String>.from(Platform.environment)
      ..remove('DART_MONTY_CORE_DIR')
      ..['NO_OPEN'] = '1'
      ..['PORT'] = '$port';
    final process = await Process.start('bash', [
      'example/web/run.sh',
    ], environment: runnerEnvironment);
    process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(output.add);
    process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(output.add);
    Chrome? chrome;
    var exited = false;
    var exitStatus = 0;
    unawaited(
      process.exitCode.then((code) {
        exited = true;
        exitStatus = code;
      }),
    );
    var stopped = false;
    Future<void> stopRunner() async {
      if (stopped) return;
      stopped = true;
      process.kill();
      try {
        await process.exitCode.timeout(const Duration(seconds: 10));
      } on TimeoutException {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode;
      }
    }

    addTearDown(() async {
      await stopRunner();
      await chrome?.close();
      for (final path in [
        'example/web/web/dart_monty_worker.js',
        'example/web/web/dart_monty_worker.wasm',
        'example/web/web/ladder_showcase.dart.js',
        'example/web/web/visualizer.dart.js',
        'example/web/web/vfs_demo.dart.js',
      ]) {
        expect(File(path).existsSync(), isFalse, reason: path);
      }
      expect(Directory('example/web/web/fixtures').existsSync(), isFalse);
      try {
        final socket = await Socket.connect(
          '127.0.0.1',
          port,
          timeout: const Duration(milliseconds: 500),
        );
        await socket.close();
        fail('runner port remains open after cleanup');
      } on SocketException {
        // The runner released the loopback port.
      }
    });
    final deadline = DateTime.now().add(const Duration(seconds: 150));
    HttpClient? client;
    while (DateTime.now().isBefore(deadline)) {
      if (exited) fail('runner exited $exitStatus early: ${output.join('\n')}');
      try {
        client = HttpClient()
          ..connectionTimeout = const Duration(milliseconds: 500);
        final response = await client
            .getUrl(Uri.parse('http://127.0.0.1:$port/vfs.html'))
            .then((request) => request.close())
            .timeout(const Duration(seconds: 1));
        await response.drain<void>();
        expect(response.statusCode, 200);
        expect(
          response.headers.value('cross-origin-opener-policy'),
          'same-origin',
        );
        expect(
          response.headers.value('cross-origin-embedder-policy'),
          'require-corp',
        );
        break;
      } on Object {
        client?.close(force: true);
        client = null;
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    expect(
      client,
      isNotNull,
      reason: 'runner readiness timed out: ${output.join('\n')}',
    );
    for (final path in ['/dart_monty_worker.js', '/dart_monty_worker.wasm']) {
      final request = await client!.getUrl(
        Uri.parse('http://127.0.0.1:$port$path'),
      );
      final response = await request.close();
      await response.drain<void>();
      expect(response.statusCode, 200, reason: path);
      expect(
        response.headers.value('cross-origin-opener-policy'),
        'same-origin',
      );
      expect(
        response.headers.value('cross-origin-embedder-policy'),
        'require-corp',
      );
    }
    chrome = await Chrome.launch(executable);
    final target = await chrome.send(
      'Target.createTarget',
      params: {'url': 'about:blank'},
    );
    final attached = await chrome.send(
      'Target.attachToTarget',
      params: {'targetId': target['targetId'], 'flatten': true},
    );
    final session = attached['sessionId'] as String;
    await chrome.send('Runtime.enable', sessionId: session);
    await chrome.send('Page.enable', sessionId: session);
    await chrome.send(
      'Page.navigate',
      params: {'url': 'http://127.0.0.1:$port/vfs.html'},
      sessionId: session,
    );
    final readyBy = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(readyBy)) {
      final probe = await chrome.send(
        'Runtime.evaluate',
        params: {
          'expression':
              "document.readyState === 'complete' && "
              "typeof window.VfsDemo?.run === 'function'",
          'returnByValue': true,
        },
        sessionId: session,
      );
      if ((probe['result'] as Map)['value'] == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final evaluated = await chrome.send(
      'Runtime.evaluate',
      params: {
        'expression': "window.VfsDemo.run('1 + 1')",
        'awaitPromise': true,
        'returnByValue': true,
      },
      sessionId: session,
    );
    expect(evaluated['exceptionDetails'], isNull);
    final payload =
        jsonDecode((evaluated['result'] as Map)['value'] as String) as Map;
    expect(payload['ok'], true);
    expect(payload['value'], 2);
    client!.close(force: true);
    await stopRunner();
    expect(exitStatus, isNot(0));
    try {
      final socket = await Socket.connect(
        '127.0.0.1',
        port,
        timeout: const Duration(seconds: 2),
      );
      await socket.close();
      fail('runner port remains open after shutdown');
    } on SocketException {
      // The server has released the loopback port.
    }
    for (final path in [
      'example/web/web/dart_monty_worker.js',
      'example/web/web/dart_monty_worker.wasm',
      'example/web/web/ladder_showcase.dart.js',
      'example/web/web/visualizer.dart.js',
      'example/web/web/vfs_demo.dart.js',
    ]) {
      expect(File(path).existsSync(), isFalse, reason: path);
    }
    expect(Directory('example/web/web/fixtures').existsSync(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 4)));
}
