@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';
import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:test/test.dart';

import '../legacy/core/unit/worker/_scripted_channel.dart';

// The native mount service is not built on the Windows wasm-host runner.
const _nativeMountServicePlatforms = '!windows';

void main() {
  test('unbound Configure matches the main wire message', () async {
    final channel = ScriptedChannel([
      (_) => [ok()],
    ]);
    final pool = await startMonty(
      const PoolOptions(minProcesses: 0, maxProcesses: 1),
      open: () => PendingSpawn((_) async => channel),
    );
    addTearDown(pool.close);
    final session = await pool.checkout();
    addTearDown(session.close);
    final expected = pb.Configure(
      scriptName: 'main.py',
      protocolVersion: 8,
      montyVersion: '1.6.0',
      executionClock: pb.ExecutionClock.WALL,
    );
    expect(channel.requests.single.configure, expected);
    expect(channel.requests.single.configure.hasTypeCheckStubs(), isFalse);
  });

  for (final backend in [
    MontyBackend.ffiWasm,
    MontyBackend.ffi,
    MontyBackend.process,
    MontyBackend.platformDefault,
  ]) {
    test(
      '$backend refuses mixed mounts before dispatch and preserves restore',
      () async {
        final source = DirectorySource.memory();
        addTearDown(source.close);
        final sourceMount = MountDir.fromSource(
          source: source,
          virtualPath: '/source',
        );
        addTearDown(sourceMount.close);
        final directory = Directory.systemTemp.createTempSync('mount-refusal-');
        addTearDown(directory.deleteSync);
        final nativeMount = MountDir(
          hostPath: directory.path,
          virtualPath: '/native',
        );
        addTearDown(nativeMount.close);
        final mounts = [sourceMount, nativeMount];
        final channel = ScriptedChannel([
          (_) => [ok()],
          (request) {
            expect(request.hasLoad(), isTrue);
            return [
              pb.ChildEvent(
                functionCall: pb.FunctionCall(functionName: 'f', callId: 1),
              ),
            ];
          },
        ]);
        final pool = await startMonty(
          PoolOptions(backend: backend, minProcesses: 0, maxProcesses: 1),
          open: () => PendingSpawn((_) async => channel),
        );
        final session = await pool.checkout(
          limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 1)),
        );
        addTearDown(() async {
          await pool.close();
          await session.close();
        });
        final refusal = throwsA(
          isA<TransportFeatureNotYetSupportedException>()
              .having(
                (error) => error.backend,
                'backend',
                backend == MontyBackend.platformDefault
                    ? MontyBackend.process
                    : backend,
              )
              .having(
                (error) => error.feature,
                'feature',
                'browser-directory-mounts',
              ),
        );
        // The session's backend overrides an unrelated caller's transport zone.
        await runZoned(() async {
          await expectLater(
            session.feedRun('1', mount: mounts, cwd: '\ud800'),
            refusal,
          );
          await expectLater(
            session.feedStart('1', mount: mounts, cwd: '\ud800'),
            refusal,
          );
          await expectLater(
            session.loadSnapshot(Uint8List(0), mount: mounts),
            refusal,
          );
        }, zoneValues: {#sessionMountTransport: 'process'});
        expect(channel.requests, hasLength(1));
        expect(
          await session.loadSnapshot(Uint8List(0)),
          isA<FunctionSnapshot>(),
        );
        expect(channel.requests, hasLength(2));
        expect(channel.remaining, 0);
      },
      testOn: backend == MontyBackend.ffiWasm
          ? _nativeMountServicePlatforms
          : null,
      tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null,
    );
  }
}
