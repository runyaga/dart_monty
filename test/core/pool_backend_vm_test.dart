@TestOn('vm')
library;

import 'dart:ffi';
import 'dart:io';

import 'package:dart_monty/dart_monty.dart';
import 'package:dart_monty/src/transport/channel_factory_io.dart'
    show platformChannelFactory;
import 'package:dart_monty/src/transport/wasm_host_guidance.dart';
import 'package:dart_monty/src/transport/worker/worker_locator.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest_data.dart';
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
    'ffiWasm refuses an absent bundled host with target-specific guidance',
    () async {
      final currentTarget = workerHostKey(Abi.current());
      final isPublished = bundledWorkerManifest.wasmHosts.containsKey(
        currentTarget,
      );
      expect(
        () => platformChannelFactory(MontyBackend.ffiWasm),
        throwsA(
          isA<MontyBackendException>().having(
            (error) => error.message,
            'message',
            isPublished
                ? contains('build_wasm_host: true')
                : allOf(
                    contains('No prebuilt wasm host is published'),
                    contains('DMW_HOST_LIBRARY'),
                  ),
          ),
        ),
      );
    },
    skip: hasWasmArtifacts ? 'DMW_HOST_LIBRARY is set for host tests.' : false,
  );

  test('wasm host guidance follows the manifest host key', () {
    final absent = WorkerManifest(targets: const {});
    const artifact = WorkerArtifact(file: 'host', bytes: 1, sha256: 'hash');
    final published = WorkerManifest(
      targets: const {},
      wasmHosts: {
        'host-key': (
          library: artifact,
          provenance: (
            sourceCommit: 'commit',
            buildInputSha256: 'input',
            bundleSha256: 'bundle',
            wasmProvenanceSha256: 'provenance',
            reactorSha256: 'reactor',
            reactorBytes: 1,
          ),
        ),
      },
    );
    expect(
      wasmHostMissingMessage(absent, 'host-key'),
      contains('No prebuilt wasm host'),
    );
    expect(
      wasmHostMissingMessage(published, 'host-key'),
      contains('build_wasm_host: true'),
    );
  });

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
