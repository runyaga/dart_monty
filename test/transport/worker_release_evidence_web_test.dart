@TestOn('browser')
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:dart_monty/src/transport/worker_channel.dart';
import 'package:dart_monty/src/transport/worker_connection.dart';
import 'package:test/test.dart';

@JS('Worker')
external JSFunction get _worker;
@JS('Worker')
external set _worker(JSFunction value);

@JS('Proxy')
extension type const _ConstructorProxy._(JSFunction _) implements JSFunction {
  external factory _ConstructorProxy(JSFunction target, JSObject handler);
}

void main() {
  for (final kill in [false, true]) {
    test(
      'termination failure leaves release evidence failed, kill: $kill',
      () async {
        final original = _worker;
        addTearDown(() => _worker = original);
        final failure = StateError('termination failed');
        final worker = JSObject();
        var greeting = true;
        void terminate() => throw failure;
        worker['terminate'] = terminate.toJS;
        worker['postMessage'] = ((JSAny? _) {
          final data = greeting
              ? (JSObject()
                  ..['ready'] = true.toJS
                  ..['jspi'] = true.toJS
                  ..['protocol'] = workerProtocolVersion.toJS)
              : (JSObject()
                  ..['events'] = Uint8List(0).toJS
                  ..['outcome'] = 0.toJS);
          greeting = false;
          scheduleMicrotask(() {
            final callback = worker['onmessage'] as JSFunction?;
            callback?.callAsFunction(worker, JSObject()..['data'] = data);
          });
        }).toJS;
        final handler = JSObject()
          ..['construct'] = ((JSFunction _, JSArray<JSAny?> _) => worker).toJS;
        _worker = _ConstructorProxy(original, handler);
        final channel = await WorkerChannel.spawn(
          WasmModuleCache('data:application/wasm;base64,AGFzbQEAAAA='),
          workerUrl: 'fixture.js',
          cancelled: Completer<void>().future,
          forceNoJspi: false,
        );
        final evidence = expectLater(
          channel.resourceRelease,
          throwsA(anything),
        );
        if (kill) {
          expect(channel.kill, throwsA(anything));
        } else {
          await expectLater(channel.close(), throwsA(anything));
        }
        await evidence.timeout(const Duration(seconds: 1));
        await expectLater(channel.close(), throwsA(anything));
        await expectLater(channel.resourceRelease, throwsA(anything));
      },
    );
  }
}
