@Tags(['acceptance'])
library;

import 'dart:async';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

const _web = bool.fromEnvironment('dart.library.js_interop');
const _limits = ResourceLimits(maxTurnDuration: Duration(seconds: 2));
const _bound = Duration(seconds: 2);

void main() {
  for (final backend in [
    if (_web) MontyBackend.browser,
    if (!_web) ...[
      MontyBackend.process,
      MontyBackend.ffi,
      MontyBackend.ffiWasm,
    ],
  ]) {
    test('$backend pool release includes idle workers', () async {
      final pool = await Monty.start(
        minProcesses: 0,
        maxProcesses: 2,
        backend: backend,
      );
      addTearDown(pool.close);
      final sessions = await Future.wait([
        pool.checkout(limits: _limits),
        pool.checkout(limits: _limits),
      ]);
      for (final session in sessions) {
        expect(await session.feedRun('42'), const MontyInt(42));
        await session.close();
      }
      final evidence = pool.resourceRelease;
      await pool.release().timeout(const Duration(seconds: 5));
      await evidence;
      await expectLater(pool.checkout(limits: _limits), throwsStateError);
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);

    test('$backend pool release owns a late startup', () async {
      final pool = await Monty.start(
        minProcesses: 0,
        maxProcesses: 1,
        backend: backend,
      );
      addTearDown(pool.close);
      final opening = expectLater(
        pool.checkout(limits: _limits),
        throwsStateError,
      );
      await pool.release().timeout(const Duration(seconds: 5));
      await opening;
      await pool.resourceRelease;
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);

    test('$backend suspended close confirms reusable return', () async {
      await Monty.withPool(
        (pool) async {
          final session = await pool.checkout(limits: _limits);
          final safe = session.safeCleanup;
          final release = session.resourceRelease;
          final snapshot = await session.feedStart(
            'f()',
            externalLookup: {
              'f': MontyHostFunction('f', (_, _) => const MontyInt(1)),
            },
          );
          expect(snapshot, isA<FunctionSnapshot>());
          final receipt = await session.closeBounded(_bound);
          await safe;
          await release;
          expect(receipt.resourceRelease, same(release));
          expect(receipt.firstCause, isNull);
          expect(receipt.deadlineExpired, isFalse);
          expect(receipt.releasePending, isFalse);
          await session.close();
          await expectLater(
            (snapshot as FunctionSnapshot).resume(
              const ExternalReturnValue(MontyInt(9)),
            ),
            throwsA(isA<StateError>()),
          );
          await pool.withSession((next) async {
            expect(await next.feedRun('42'), const MontyInt(42));
          }, limits: _limits);
        },
        maxProcesses: 1,
        backend: backend,
      );
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);

    test(
      '$backend active close confirms retirement after print blockage',
      () async {
        await Monty.withPool(
          (pool) async {
            final session = await pool.checkout(limits: _limits);
            final entered = Completer<void>();
            final unblock = Completer<void>();
            final feeding = expectLater(
              session.feedRun(
                'print(1)',
                printCallback: (_, _) {
                  entered.complete();
                  return unblock.future;
                },
              ),
              throwsA(isA<MontyCrashedError>()),
            );
            await entered.future;
            final closing = session.closeBounded(_bound);
            await session.safeCleanup;
            await feeding;
            final receipt = await closing;
            expect(receipt.firstCause, isA<MontyCrashedError>());
            await receipt.resourceRelease.timeout(const Duration(seconds: 5));
            unblock.completeError(
              StateError('late callback'),
              StackTrace.current,
            );
            await pool.withSession((next) async {
              expect(await next.feedRun('42'), const MontyInt(42));
            }, limits: _limits);
          },
          maxProcesses: 1,
          backend: backend,
        );
      },
      tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null,
    );

    test('$backend close discards a late host answer before reuse', () async {
      await Monty.withPool(
        (pool) async {
          final session = await pool.checkout(limits: _limits);
          final entered = Completer<void>();
          final answer = Completer<MontyValue>();
          final feeding = expectLater(
            session.feedRun(
              'f()',
              externalLookup: {
                'f': MontyHostFunction('f', (_, _) {
                  entered.complete();
                  return answer.future;
                }),
              },
            ),
            throwsA(isA<StateError>()),
          );
          await entered.future;
          final receipt = await session.closeBounded(_bound);
          await session.safeCleanup;
          await feeding;
          await receipt.resourceRelease;
          answer.complete(const MontyInt(99));
          await pool.withSession((next) async {
            expect(await next.feedRun('42'), const MontyInt(42));
          }, limits: _limits);
        },
        maxProcesses: 1,
        backend: backend,
      );
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);
  }
}
