import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

void main() {
  test(
    'the public API selects a backend and exposes its typed refusal',
    () async {
      const backend = bool.fromEnvironment('dart.library.js_interop')
          ? MontyBackend.process
          : MontyBackend.browser;
      await expectLater(
        Monty.start(
          backend: backend,
        ),
        throwsA(
          isA<MontyBackendException>().having(
            (error) => error.backend,
            'backend',
            backend,
          ),
        ),
      );
    },
  );

  test('the public API imports and calls a host module', () async {
    final pool = await Monty.start();
    addTearDown(pool.close);
    final session = await pool.checkout(
      externalModules: {
        'host_tools': .module(
          ExternalModule({
            'answer': ExternalFunction('answer', (_, _) => const MontyInt(42)),
          }),
        ),
      },
    );
    addTearDown(session.close);
    expect(
      await session.feedRun('import host_tools\nhost_tools.answer()'),
      const MontyInt(42),
    );
  });

  test('MontyNone is a MontyValue with a null Dart projection', () {
    const MontyValue value = MontyNone();
    expect(value, isA<MontyNone>());
    expect(value.dartValue, isNull);
    expect(value, const MontyNone());
  });
}
