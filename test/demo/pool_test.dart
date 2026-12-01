@Tags(['demo', 'browser'])
library;

import 'package:dart_monty/dart_monty.dart';
import 'package:test/test.dart';

const _web = bool.fromEnvironment('dart.library.js_interop');

void main() {
  for (final backend in [
    if (_web) MontyBackend.browser,
    if (!_web) ...[
      MontyBackend.process,
      MontyBackend.ffi,
      MontyBackend.ffiWasm,
    ],
  ]) {
    test('${backend.name}: start a pool, run Python, close it', () async {
      final pool = await Monty.start(
        checkoutTimeout: const Duration(seconds: 5),
        maxProcesses: 1,
        backend: backend,
      );
      try {
        await pool.withSession((session) async {
          expect(await session.feedRun('6 * 7'), const MontyInt(42));
        }, limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)));
      } finally {
        await pool.close();
      }
    }, tags: backend == MontyBackend.ffiWasm ? ['wasm-host'] : null);
  }
}
