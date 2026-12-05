@Tags(['acceptance'])
library;

import 'dart:async';

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

const _web = bool.fromEnvironment('dart.library.js_interop');
const _limits = ResourceLimits(maxTurnDuration: Duration(seconds: 2));

void main() {
  for (final backend in [
    if (_web) MontyBackend.browser,
    if (!_web) ...[
      MontyBackend.process,
      MontyBackend.ffi,
      MontyBackend.ffiWasm,
    ],
  ]) {
    group(backend.name, () {
      late Monty pool;
      setUp(() async {
        pool = await Monty.start(
          checkoutTimeout: const Duration(seconds: 5),
          maxProcesses: 2,
          backend: backend,
        );
        addTearDown(pool.close);
      });

      test('globals survive FIFO feeds and ordinary Python errors', () async {
        final session = await pool.checkout(limits: _limits);
        addTearDown(session.close);
        await session.feedRun('value = 40');
        final results = await Future.wait([
          session.feedRun('value += 1\nvalue'),
          session.feedRun('value += 1\nvalue'),
        ]);
        expect(results, [const MontyInt(41), const MontyInt(42)]);
        await expectLater(
          session.feedRun('1 / 0'),
          throwsA(isA<MontyRuntimeError>()),
        );
        expect(await session.feedRun('value + 1'), const MontyInt(43));
        final sibling = await pool.checkout(limits: _limits);
        addTearDown(sibling.close);
        await expectLater(
          sibling.feedRun('value'),
          throwsA(isA<MontyRuntimeError>()),
        );
        await session.close();
        expect(await sibling.feedRun('42'), const MontyInt(42));
      });

      for (final mode in ['sync', 'async']) {
        test(
          'module factories retry failure and cache per session $mode',
          () async {
            var calls = 0;
            FutureOr<ExternalModule> factory() {
              calls++;
              if (calls == 1) {
                if (mode == 'async') {
                  return Future<ExternalModule>.error(StateError('failure'));
                }
                throw StateError('failure');
              }
              final module = ExternalModule({'value': calls});
              return mode == 'async' ? Future.value(module) : module;
            }

            final modules = <String, ModuleRegistration>{
              'app': .factory(factory),
            };
            final first = await pool.checkout(
              limits: _limits,
              externalModules: modules,
            );
            addTearDown(first.close);
            expect(calls, 0);
            await expectLater(
              first.feedRun('import app'),
              throwsA(isA<MontyRuntimeError>()),
            );
            const source = 'from app import value\nvalue';
            expect(await first.feedRun(source), const MontyInt(2));
            expect(await first.feedRun(source), const MontyInt(2));
            final second = await pool.checkout(
              limits: _limits,
              externalModules: modules,
            );
            addTearDown(second.close);
            expect(await second.feedRun(source), const MontyInt(3));
            modules['app'] = .factory(() => throw StateError('cache lost'));
            expect(await first.feedRun(source), const MontyInt(2));
            expect(calls, 3);
            await first.close();
            modules['app'] = .factory(factory);
            final reused = await pool.checkout(
              limits: _limits,
              externalModules: modules,
            );
            addTearDown(reused.close);
            expect(await reused.feedRun(source), const MontyInt(4));
          },
        );
      }

      test('direct module entries reflect changes between feeds', () async {
        final modules = <String, ModuleRegistration>{
          'app': .module(ExternalModule({'value': 1})),
        };
        final session = await pool.checkout(
          limits: _limits,
          externalModules: modules,
        );
        addTearDown(session.close);
        await session.feedRun('from app import value as old');
        modules['app'] = .module(ExternalModule({'value': 42}));
        expect(
          await session.feedRun('import app\napp.value'),
          const MontyInt(42),
        );
        expect(await session.feedRun('old'), const MontyInt(1));
        modules.remove('app');
        await expectLater(
          session.feedRun('import app'),
          throwsA(isA<MontyRuntimeError>()),
        );
        modules['fresh'] = .module(ExternalModule({'value': 7}));
        expect(
          await session.feedRun('from fresh import value\nvalue + old'),
          const MontyInt(8),
        );
      });

      test('module conversion failure retains the installed factory', () async {
        var calls = 0;
        final session = await pool.checkout(
          limits: _limits,
          externalModules: {
            'app': .factory(() {
              calls++;
              return ExternalModule({'bad': Object(), 'value': 42});
            }),
          },
        );
        addTearDown(session.close);
        await expectLater(
          session.feedRun('from app import bad'),
          throwsA(isA<MontyRuntimeError>()),
        );
        await expectLater(
          session.feedRun('from app import value\nvalue'),
          throwsA(isA<MontyRuntimeError>()),
        );
        expect(calls, 1);
        expect(await session.feedRun('42'), const MontyInt(42));
      });

      test('factory result outside its declared type is rejected', () async {
        final session = await pool.checkout(
          limits: _limits,
          externalModules: {
            'app': const ModuleRegistration.factory(_invalidFactoryResult),
          },
        );
        addTearDown(session.close);
        await expectLater(
          session.feedRun('import app'),
          throwsA(
            isA<MontyRuntimeError>().having(
              (error) => error.exception.message,
              'message',
              contains(
                "int' is not a subtype of type 'ExternalModule' in type cast",
              ),
            ),
          ),
        );
      });

      test('host dataclass stays live across feeds', () async {
        const user = _User('alice', 30);
        final type = HostClass<_User>(
          'User',
          isDataclass: true,
          instance: (
            fields: {
              'name': (user) => MontyString(user.name),
              'age': (user) => MontyInt(user.age),
            },
            properties: const {},
            methods: const {},
          ),
        );
        final instance = ClassInstance(
          user,
          classType: ClassType(type),
          policies: const ExposurePolicies(
            eagerAttrs: ExposurePolicy.allPublic(),
          ),
        );
        final session = await pool.checkout(limits: _limits);
        addTearDown(session.close);
        await session.feedRun(
          'user = make_user()',
          externalLookup: {
            'make_user': ExternalFunction('make_user', (_, _) => instance),
          },
        );
        expect(await session.feedRun('user.name'), const MontyString('alice'));
        expect(
          (await session.feedRun(
            'import dataclasses\n'
            '[type(user).__name__, dataclasses.is_dataclass(user), user.age]',
          )).dartValue,
          ['User', true, 30],
        );
        expect((await session.feedRun('user')).dartValue, same(user));
      });

      test('cwd and OS callbacks are supplied on direct feeds', () async {
        final session = await pool.checkout(
          limits: _limits,
          osPolicy: const OsPolicy(sleep: .callHost),
        );
        addTearDown(session.close);
        final files = OSAccess(
          files: [MemoryFile('/work/seed', const TextFileContent('value'))],
        );
        expect(
          await session.feedRun(
            'from pathlib import Path\n'
            "Path('seed').read_text()",
            cwd: '/work',
            os: files.call,
          ),
          const MontyString('value'),
        );
        expect(
          await session.feedRun(
            'import os\nos.getcwd()',
            os: files.call,
          ),
          const MontyString('/work'),
        );
        final calls = <String>[];
        await session.feedRun(
          'import time\ntime.sleep(1)',
          os: (name, args, kwargs) {
            calls.add(name);
            return const MontyNone();
          },
        );
        expect(calls, ['time.sleep']);
      });
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);
  }
}

Future<ExternalModule> _invalidFactoryResult() => Future<ExternalModule>.value(
  Function.apply(() => 42, const []) as ExternalModule,
);

final class _User {
  const _User(this.name, this.age);
  final String name;
  final int age;
}
