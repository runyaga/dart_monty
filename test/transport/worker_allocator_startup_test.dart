@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  for (final reactor in [false, true]) {
    test(
      '${reactor ? 'reactor' : 'WASI command'} arms allocator at startup',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'allocator-startup-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final worker = Directory('native/worker').absolute.path;
        await File('${directory.path}/Cargo.toml').writeAsString('''
[package]
name = "allocator_startup_${reactor ? 'reactor' : 'command'}"
version = "0.0.0"
edition = "2024"
[dependencies]
monty-proto = { version = "=1.6.0", features = ["worker"] }
monty-types = { version = "=1.6.0", features = ["tzdb-bundled"] }
monty-alloc = "=1.6.0"
''');
        await File('$worker/Cargo.lock').copy('${directory.path}/Cargo.lock');
        await Directory('${directory.path}/src').create();
        final source = reactor
            ? '$worker/src/wasm.rs'
            : '$worker/src/bin/support/wasi.rs';
        await File('${directory.path}/src/main.rs').writeAsString('''
${reactor ? '#[global_allocator]\nstatic ALLOC: monty_alloc::LimitedAllocator = monty_alloc::LimitedAllocator;' : ''}
#[path = ${jsonEncode(source)}]
mod subject;
fn main() {}
''');
        final result = await Process.run(
          'cargo',
          [
            'test',
            '--manifest-path',
            '${directory.path}/Cargo.toml',
            '--',
            '--test-threads=1',
          ],
          stdoutEncoding: null,
          stderrEncoding: null,
          workingDirectory: worker,
          // CI's target directory persists, so dependencies build once.
          environment: {
            'CARGO_TARGET_DIR':
                Platform.environment['CARGO_TARGET_DIR'] ?? '$worker/target',
          },
        );
        expect(
          result.exitCode,
          0,
          reason:
              utf8.decode(result.stdout as List<int>, allowMalformed: true) +
              utf8.decode(result.stderr as List<int>, allowMalformed: true),
        );
      },
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
