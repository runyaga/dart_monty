// Subject: public pool isolation and PID reporting.
@TestOn('vm')
@Tags(['demo'])
library;

import 'dart:io';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

void main() {
  for (final backend in [
    MontyBackend.process,
    MontyBackend.ffi,
    MontyBackend.ffiWasm,
  ]) {
    test('${backend.name} reports isolation and executes Python', () async {
      final pool = await Monty.start(
        checkoutTimeout: const Duration(seconds: 5),
        maxProcesses: 1,
        backend: backend,
      );
      try {
        final session = await pool.checkout(
          limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)),
        );
        try {
          stdout
            ..writeln('isolation: ${pool.isolation.name}')
            ..writeln('workerPid: ${session.workerPid}');
          final process = backend == MontyBackend.process;
          expect(
            pool.isolation,
            process
                ? Isolation.process
                : backend == MontyBackend.ffiWasm
                ? Isolation.wasm
                : Isolation.none,
          );
          expect(session.workerPid, process ? greaterThan(0) : isNull);
          final result = await session.feedRun('6 * 7');
          stdout.writeln('6 * 7 = $result');
          expect(result, const MontyInt(42));
        } finally {
          await session.close();
        }
      } finally {
        await pool.release();
      }
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);
  }
}
