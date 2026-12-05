@TestOn('vm')
library;

import 'dart:io';

import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/transport/ffi_channel_factory.dart';
import 'package:dart_monty/src/transport/wasm_channel_factory.dart';
import 'package:test/test.dart';

void main() {
  late Directory directory;
  late String libraryPath;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('factory-protocol-');
    libraryPath =
        '${directory.path}/mismatch.${Platform.isMacOS ? 'dylib' : 'so'}';
    final source = File('${directory.path}/mismatch.c');
    await source.writeAsString(r'''
#include <stdint.h>
#include <stddef.h>
#define API(prefix) \
int64_t prefix##_init(void *data) { return 0; } \
uint32_t prefix##_protocol_version(void) { return 99; } \
int64_t prefix##_open(int64_t port) { return -1; } \
int64_t prefix##_dispatch(int64_t handle, uint8_t *bytes, size_t len) { return -1; } \
int64_t prefix##_cancel(int64_t handle) { return -1; } \
int64_t prefix##_close(int64_t handle) { return -1; }
API(dmn)
API(dmw_host)
''');
    final compile = await Process.run('cc', [
      '-shared',
      '-fPIC',
      source.path,
      '-o',
      libraryPath,
    ]);
    expect(compile.exitCode, 0, reason: '${compile.stderr}');
  });
  tearDownAll(() => directory.delete(recursive: true));

  for (final wasm in [false, true]) {
    test(
      '${wasm ? 'wasm host' : 'FFI'} protocol mismatch stays fatal',
      () async {
        final pending = wasm
            ? wasmChannelFactory(libraryPath: libraryPath).open()
            : ffiChannelFactory().open(workerLocation: libraryPath);
        addTearDown(pending.cancel);
        await expectLater(
          pending.ready,
          throwsA(
            isA<MontyCrashedError>()
                .having((error) => error.cause, 'cause', CrashCause.fatal)
                .having(
                  (error) => error.toString(),
                  'protocol',
                  contains('protocol 99'),
                ),
          ),
        );
      },
    );
  }
}
