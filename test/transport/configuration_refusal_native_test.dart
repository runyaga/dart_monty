@TestOn('vm')
library;

import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:test/test.dart';

import '../support/observed_native_channels.dart';

void main() {
  test('process Configure refusal leaves the pool reusable', () async {
    final pool = await Monty.start(
      backend: MontyBackend.process,
      maxProcesses: 1,
    );
    addTearDown(pool.close);
    await expectLater(
      pool.checkout(typeCheckStubs: 'x = ${'[' * 1000}0${']' * 1000}'),
      throwsA(
        isA<ArgumentError>().having(
          (error) => error.message,
          'message',
          contains('invalid type_check_stubs'),
        ),
      ),
    );
    final session = await pool.checkout();
    expect(await session.feedRun('6 * 7'), const MontyInt(42));
    await session.close();
  });

  test(
    'FFI Configure refusal destroys its handle and permits another checkout',
    () async {
      var refuse = true;
      final factory = ObservedFfi(
        rewriteRequest: (request) {
          if (request.hasConfigure() && refuse) {
            refuse = false;
            request.configure.osPolicy = pb.OsPolicy(
              timezone: pb.SandboxTimeZone(named: 'Invalid/Timezone'),
            );
          }
        },
      );
      final pool = await startMonty(
        const PoolOptions(maxProcesses: 1),
        open: factory.open,
      );
      addTearDown(pool.close);
      await expectLater(
        pool.checkout(),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            contains('invalid os_policy'),
          ),
        ),
      );
      final session = await pool.checkout();
      expect(await session.feedRun('6 * 7'), const MontyInt(42));
      await session.close();
      await pool.close();
      await factory.expectDestroyed();
      expect(factory.handles, hasLength(2));
      expect(factory.cancellations, greaterThanOrEqualTo(1));
    },
  );
}
