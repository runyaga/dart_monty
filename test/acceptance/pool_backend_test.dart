@Tags(['acceptance'])
library;

import 'dart:async';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

const _web = bool.fromEnvironment('dart.library.js_interop');
const _limits = ResourceLimits(maxTurnDuration: Duration(seconds: 2));

void main() {
  for (final backend in [
    MontyBackend.platformDefault,
    if (_web) MontyBackend.browser,
    if (!_web) ...[
      MontyBackend.process,
      MontyBackend.ffi,
      MontyBackend.ffiWasm,
    ],
  ]) {
    group(backend.name, () {
      // Subject: public transport reporting.
      test('isolation and PID report the selected transport', () async {
        await Monty.withPool(
          (pool) async {
            final expected = _web
                ? Isolation.webWorker
                : backend == MontyBackend.ffiWasm
                ? Isolation.wasm
                : backend == MontyBackend.ffi
                ? Isolation.none
                : Isolation.process;
            expect(pool.isolation, expected);
            final session = await pool.checkout(limits: _limits);
            addTearDown(session.close);
            expect(
              session.workerPid,
              expected == Isolation.process ? greaterThan(0) : isNull,
            );
            await session.close();
            expect(session.workerPid, isNull);
          },
          maxProcesses: 1,
          backend: backend,
        );
      });

      test(
        'checkout, feed, host functions, OS calls, prints and reuse',
        () async {
          await Monty.withPool(
            (pool) async {
              final session = await pool.checkout(
                limits: _limits,
                osPolicy: const OsPolicy(sleep: .callHost),
              );
              addTearDown(session.close);
              final prints = <String>[];
              final calls = <String>[];
              expect(
                await session.feedRun(
                  'import time\ntime.sleep(10)\nprint("hello")\n'
                  'x = f(20)\nx + 1',
                  externalLookup: {
                    'f': ExternalFunction('f', (args, kwargs) {
                      expect(args, [const MontyInt(20)]);
                      expect(kwargs, isEmpty);
                      return const MontyInt(41);
                    }),
                  },
                  printCallback: (_, text) => prints.add(text),
                  os: (name, args, kwargs) {
                    calls.add(name);
                    return const MontyNone();
                  },
                ),
                const MontyInt(42),
              );
              expect(prints.join(), 'hello\n');
              expect(calls, ['time.sleep']);
              expect(await session.feedRun('x'), const MontyInt(41));
              await session.close();
              await session.close();
              await pool.withSession((next) async {
                expect(await next.feedRun('6 * 7'), const MontyInt(42));
              }, limits: _limits);
            },
            maxProcesses: 1,
            backend: backend,
          );
        },
      );

      for (final limits in [
        const ResourceLimits(maxFeedDuration: Duration(milliseconds: 20)),
        const ResourceLimits(maxTurnDuration: Duration(milliseconds: 20)),
      ]) {
        final kind = limits.maxFeedDuration == null ? 'turn' : 'feed';
        test('caller $kind duration is enforced cooperatively', () async {
          await Monty.withPool(
            (pool) async {
              await pool.withSession((session) async {
                await expectLater(
                  session.feedRun('while True: pass'),
                  throwsA(isA<MontyRuntimeError>()),
                );
                expect(await session.feedRun('42'), const MontyInt(42));
              }, limits: limits);
            },
            maxProcesses: 1,
            backend: backend,
            feedDurationLimitGrace: null,
            turnDurationLimitGrace: null,
          );
        });
      }

      test('session dump and load', () async {
        await Monty.withPool(
          (pool) async {
            final session = await pool.checkout(limits: _limits);
            addTearDown(session.close);
            await session.feedRun('x = 41');
            final dump = await session.dump();
            await session.close();
            await pool.withSession((next) async {
              await next.loadSession(dump);
              expect(await next.feedRun('x + 1'), const MontyInt(42));
            }, limits: _limits);
          },
          maxProcesses: 1,
          backend: backend,
        );
      });

      for (final snapshot in [false, true]) {
        test('wrong dump kind rejects load (snapshot: $snapshot)', () async {
          await Monty.withPool(
            (pool) async {
              final session = await pool.checkout(limits: _limits);
              addTearDown(session.close);
              if (snapshot) {
                await session.feedRun('x = 41');
              } else {
                await session.feedStart('missing_name');
              }
              final dump = await session.dump();
              await session.close();
              await pool.withSession((next) async {
                await expectLater(
                  snapshot ? next.loadSnapshot(dump) : next.loadSession(dump),
                  throwsA(
                    isA<MontyRuntimeError>()
                        .having(
                          (error) => error.exception.excType,
                          'exception type',
                          'RuntimeError',
                        )
                        .having(
                          (error) => error.exception.message,
                          'message',
                          snapshot
                              ? 'this dump is an idle session — use '
                                    'load_session() to restore it'
                              : 'this dump is a suspended snapshot — use '
                                    'load_snapshot() to resume it',
                        ),
                  ),
                );
              }, limits: _limits);
            },
            maxProcesses: 1,
            backend: backend,
          );
        });
      }

      test('snapshot dump, load and resume', () async {
        await Monty.withPool(
          (pool) async {
            final session = await pool.checkout(limits: _limits);
            addTearDown(session.close);
            final snapshot =
                await session.feedStart(
                      'f() + 1',
                      externalLookup: {
                        'f': ExternalFunction(
                          'f',
                          (_, _) => const MontyInt(0),
                        ),
                      },
                    )
                    as FunctionSnapshot;
            final dump = await snapshot.dump();
            await session.close();
            await pool.withSession((next) async {
              final restored =
                  await next.loadSnapshot(dump) as FunctionSnapshot;
              final result =
                  await restored.resume(
                        const ExternalReturnValue(MontyInt(41)),
                      )
                      as MontyComplete;
              expect(result.output, const MontyInt(42));
            }, limits: _limits);
          },
          maxProcesses: 1,
          backend: backend,
        );
      });

      test(
        'close cancels a pending host call and discards its late answer',
        () async {
          await Monty.withPool(
            (pool) async {
              final session = await pool.checkout(limits: _limits);
              addTearDown(session.close);
              final entered = Completer<void>();
              final answer = Completer<MontyValue>();
              final feeding = session.feedRun(
                'f()',
                externalLookup: {
                  'f': ExternalFunction('f', (_, _) {
                    entered.complete();
                    return answer.future;
                  }),
                },
              );
              final failed = expectLater(feeding, throwsA(isA<StateError>()));
              await entered.future;
              await session.close();
              await failed;
              answer.complete(const MontyInt(1));
              await pool.withSession((next) async {
                expect(await next.feedRun('42'), const MontyInt(42));
              }, limits: _limits);
            },
            maxProcesses: 1,
            backend: backend,
          );
        },
      );
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);
  }

  if (_web) {
    test('browser reports failed startup', () async {
      await expectLater(
        Monty.start(
          workerLocation: '/missing-monty-pool-backend/',
          backend: MontyBackend.browser,
        ),
        throwsA(isA<MontyCrashedError>()),
      );
    });

    for (final backend in [
      MontyBackend.process,
      MontyBackend.ffi,
      MontyBackend.ffiWasm,
    ]) {
      test('web refuses $backend before acquisition', () async {
        await expectLater(
          Monty.start(
            minProcesses: 0,
            backend: backend,
          ),
          throwsA(isA<MontyBackendException>()),
        );
      });
    }
  }
}
