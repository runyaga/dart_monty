@TestOn('vm')
library;

import 'dart:io';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

void main() {
  final hasWasmArtifacts = Platform.environment.containsKey('DMW_HOST_LIBRARY');
  for (final (backend, minProcesses) in [
    (MontyBackend.process, 0),
    (MontyBackend.ffi, 1),
  ]) {
    test('$backend defers acquisition until checkout', () async {
      final pool = await Monty.start(
        minProcesses: minProcesses,
        maxProcesses: 1,
        workerLocation: '/missing/monty-worker',
        backend: backend,
      );
      addTearDown(pool.close);
      expect(pool, isA<Monty>());
      expect(
        pool.isolation,
        backend == MontyBackend.ffi ? Isolation.none : Isolation.process,
      );
      await expectLater(
        pool.checkout(
          limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 1)),
        ),
        throwsA(isA<MontyCrashedError>()),
      );
      await pool.close();
      await pool.close();
    });
  }

  test(
    'ffiWasm defers acquisition until checkout',
    () async {
      final pool = await Monty.start(
        maxProcesses: 1,
        backend: MontyBackend.ffiWasm,
      );
      addTearDown(pool.close);
      expect(pool, isA<Monty>());
      expect(pool.isolation, Isolation.wasm);
      final session = await pool.checkout();
      addTearDown(session.close);
      expect(await session.feedRun('6 * 7'), const MontyInt(42));
    },
    tags: ['wasm-host'],
  );

  test(
    'ffiWasm refuses an absent bundled host before acquisition',
    () async {
      await expectLater(
        Monty.start(
          backend: MontyBackend.ffiWasm,
        ),
        throwsA(
          isA<MontyBackendException>().having(
            (error) => error.message,
            'message',
            contains('build_wasm_host: true'),
          ),
        ),
      );
    },
    skip: hasWasmArtifacts ? 'DMW_HOST_LIBRARY is set for host tests.' : false,
  );

  test('process reports failed eager startup', () async {
    await expectLater(
      Monty.start(
        maxProcesses: 1,
        workerLocation: '/missing/monty-worker',
        backend: MontyBackend.process,
      ),
      throwsA(isA<MontyCrashedError>()),
    );
  });

  test('missing FFI library never falls back to an executable', () async {
    final directory = await Directory.systemTemp.createTemp('pool-backend-');
    addTearDown(() => directory.delete(recursive: true));
    final executable = File('${directory.path}/worker');
    await executable.writeAsString(
      '#!/bin/sh\n'
      r'printf spawned > "$0.spawned"'
      '\n',
    );
    final chmod = await Process.run('chmod', ['+x', executable.path]);
    expect(chmod.exitCode, 0);
    final pool = await Monty.start(
      workerLocation: executable.path,
      backend: MontyBackend.ffi,
    );
    addTearDown(pool.close);
    await expectLater(
      pool.checkout(
        limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 1)),
      ),
      throwsA(isA<MontyCrashedError>()),
    );
    expect(File('${executable.path}.spawned').existsSync(), isFalse);
  });

  test('native refuses browser before acquisition', () async {
    await expectLater(
      Monty.start(
        minProcesses: 0,
        backend: MontyBackend.browser,
      ),
      throwsA(isA<MontyBackendException>()),
    );
  });

  test(
    'default FFI startup loads the library only on bounded checkout',
    () async {
      final pool = await Monty.start(
        checkoutTimeout: const Duration(milliseconds: 50),
        maxProcesses: 1,
        workerLocation: '/missing/monty-worker',
        backend: MontyBackend.ffi,
      );
      addTearDown(pool.close);
      for (final limits in [null, const ResourceLimits(maxMemory: 1024)]) {
        await expectLater(
          pool.checkout(limits: limits),
          throwsA(isA<MontyBackendException>()),
        );
      }
      await expectLater(
        pool.withSession((_) async {}, limits: const ResourceLimits()),
        throwsA(isA<MontyBackendException>()),
      );
      // Subject: guard ordering and failed-open capacity.
      for (final limits in [
        const ResourceLimits(maxFeedDuration: Duration(microseconds: -1)),
        const ResourceLimits(maxTurnDuration: Duration(microseconds: -1)),
      ]) {
        await expectLater(pool.checkout(limits: limits), throwsArgumentError);
        await expectLater(
          pool.withSession((_) async {}, limits: limits),
          throwsArgumentError,
        );
      }
      for (final limits in [
        const ResourceLimits(maxTurnDuration: Duration(seconds: 1)),
        const ResourceLimits(maxFeedDuration: Duration(seconds: 1)),
      ]) {
        await expectLater(
          pool.checkout(limits: limits),
          throwsA(
            isA<MontyCrashedError>().having(
              (error) => error.toString(),
              'message',
              contains('FFI library acquisition failed'),
            ),
          ),
        );
      }
    },
  );
}
