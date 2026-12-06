@TestOn('vm')
library;

import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

void main() {
  late Directory directory;
  late String libraryPath;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('factory-protocol-');
    final extension = Platform.isWindows
        ? 'dll'
        : Platform.isMacOS
        ? 'dylib'
        : 'so';
    libraryPath = '${directory.path}/mismatch.$extension';
    final source = File('${directory.path}/mismatch.c');
    await source.writeAsString(r'''
#include <stdint.h>
#include <stddef.h>
#ifdef _WIN32
#define EXPORT __declspec(dllexport)
#else
#define EXPORT
#endif
#define API(prefix) \
EXPORT int64_t prefix##_init(void *data) { return 0; } \
EXPORT uint32_t prefix##_protocol_version(void) { return 99; } \
EXPORT int64_t prefix##_open(int64_t port) { return -1; } \
EXPORT int64_t prefix##_dispatch(int64_t handle, uint8_t *bytes, size_t len) { return -1; } \
EXPORT int64_t prefix##_cancel(int64_t handle) { return -1; } \
EXPORT int64_t prefix##_close(int64_t handle) { return -1; }
API(dmn)
API(dmw_host)
''');
    final compile = Platform.isWindows
        ? await _compileWindows(source, libraryPath)
        : await Process.run('cc', [
            '-shared',
            '-fPIC',
            source.path,
            '-o',
            libraryPath,
          ]);
    expect(compile.exitCode, 0, reason: '${compile.stdout}${compile.stderr}');
  });
  tearDownAll(() => directory.delete(recursive: true));

  for (final wasm in [false, true]) {
    test(
      '${wasm ? 'wasm host' : 'FFI'} protocol mismatch stays fatal',
      () async {
        // A child process releases the loaded DLL before fixture deletion.
        final probe = await Process.run(Platform.resolvedExecutable, [
          '--packages=${(await Isolate.packageConfig)!.toFilePath()}',
          'tool/factory_protocol_mismatch_probe.dart',
          libraryPath,
          if (wasm) 'wasm' else 'ffi',
        ]);
        expect(probe.exitCode, 0, reason: '${probe.stdout}${probe.stderr}');
        expect(probe.stdout, contains('fatal protocol 99'));
      },
    );
  }
}

Future<ProcessResult> _compileWindows(File source, String libraryPath) async {
  final programFiles = Platform.environment['ProgramFiles(x86)']!;
  final installation = await Process.run(
    '$programFiles/Microsoft Visual Studio/Installer/vswhere.exe',
    [
      '-latest',
      '-products',
      '*',
      '-requires',
      'Microsoft.VisualStudio.Component.VC.Tools.x86.x64',
      '-property',
      'installationPath',
    ],
  );
  expect(installation.exitCode, 0, reason: '${installation.stderr}');
  final path = (installation.stdout as String).trim();
  expect(path, isNotEmpty, reason: 'Visual C++ build tools are required');
  final script = File('${source.parent.path}/compile.cmd');
  await script.writeAsString('''
@echo off
call "$path\\VC\\Auxiliary\\Build\\vcvars64.bat" >nul
if errorlevel 1 exit /b %errorlevel%
cl /nologo /LD "${source.path}" /link /OUT:"$libraryPath"
''');
  return Process.run('cmd.exe', [
    '/d',
    '/c',
    script.path,
  ], workingDirectory: source.parent.path);
}
