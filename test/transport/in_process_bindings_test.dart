@TestOn('vm')
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/frame.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/worker_connection.dart';
import 'package:test/test.dart';

import '../support/observed_native_channels.dart';

void main() {
  _testInitialization();
  _testLifecycle();
  _testDispatch();
  _testResolution();
}

void _testInitialization() {
  test('initializes API DL and reports the built worker protocol', () {
    expect(_bindings().protocolVersion, workerProtocolVersion);
    expect(_bindings().open(0), -1);
  });

  test('resolves the bundled worker code asset', () {
    expect(contributorBindings().protocolVersion, workerProtocolVersion);
  });
}

void _testLifecycle() {
  test('opens a handle and closes after native exit notification', () async {
    final bindings = _bindings();
    final port = ReceivePort();
    final messages = StreamIterator<Object?>(port);
    try {
      final handle = bindings.open(port.sendPort.nativePort);
      expect(handle, greaterThan(0));
      expect(bindings.close(handle), 0);
      expect(await messages.moveNext().timeout(_deadline), isTrue);
      expect(messages.current, 3);
      expect(bindings.close(handle), -1);
      expect(bindings.cancel(handle), -1);
      expect(bindings.dispatch(handle, Uint8List(0)), -1);
    } finally {
      await messages.cancel();
      port.close();
    }
  });

  test('cancel requests native exit', () async {
    final bindings = _bindings();
    final port = ReceivePort();
    try {
      final handle = bindings.open(port.sendPort.nativePort);
      expect(handle, greaterThan(0));
      expect(bindings.cancel(handle), 0);
      expect(await port.first.timeout(_deadline), 3);
      expect(bindings.cancel(handle), -1);
      expect(bindings.close(handle), -1);
      expect(bindings.dispatch(handle, Uint8List(0)), -1);
    } finally {
      port.close();
    }
  });
}

void _testDispatch() {
  test(
    'dispatch copies a shutdown frame and posts outcome before exit',
    () async {
      final bindings = _bindings();
      final port = ReceivePort();
      try {
        final messages = StreamIterator<Object?>(port);
        addTearDown(messages.cancel);
        final handle = bindings.open(port.sendPort.nativePort);
        expect(handle, greaterThan(0));
        final frame = Frame.encode(pb.ParentRequest(shutdown: pb.Shutdown()));
        expect(bindings.dispatch(handle, frame), 0);
        frame.fillRange(0, frame.length, 255);
        final outcomes = <int>[];
        while (await messages.moveNext().timeout(_deadline)) {
          final message = messages.current;
          if (message is int) outcomes.add(message);
          if (message == 3) break;
        }
        expect(outcomes, [1, 3]);
        expect(bindings.close(handle), -1);
        expect(bindings.cancel(handle), -1);
        expect(bindings.dispatch(handle, Uint8List(0)), -1);
      } finally {
        port.close();
      }
    },
  );
}

void _testResolution() {
  test('a library without worker symbols fails during resolution', () {
    final systemLibrary = switch (Platform.operatingSystem) {
      'macos' => '/usr/lib/libSystem.B.dylib',
      'windows' => 'kernel32.dll',
      _ => 'libc.so.6',
    };
    expect(
      () => createInProcessBindings(libraryPath: systemLibrary),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          contains('dmn_init'),
        ),
      ),
    );
  });

  test('a missing library fails without a process fallback', () {
    expect(
      () => createInProcessBindings(libraryPath: '/missing/monty-worker'),
      throwsArgumentError,
    );
  });
}

const _deadline = Duration(seconds: 5);

InProcessBindings _bindings() {
  final file = File.fromUri(
    Directory.current.uri.resolve(
      'lib/src/bin/${Platform.operatingSystem}-${_architecture()}/'
      '${_libraryName()}',
    ),
  );

  return createInProcessBindings(libraryPath: file.path);
}

String _architecture() => Platform.version.contains('arm64') ? 'arm64' : 'x64';

String _libraryName() => switch (Platform.operatingSystem) {
  'macos' => 'libdart_monty_worker.dylib',
  'windows' => 'dart_monty_worker.dll',
  _ => 'libdart_monty_worker.so',
};
