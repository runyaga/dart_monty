# Test a host callback

`FakeMontySession` drives the Dart session code from queued worker events.
It needs no worker or Python interpreter. Use it to test host callbacks,
OS handlers, output capture and session cleanup.

## Queue results and inspect answers

This adapts the feed from [01_one_shot.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/01_one_shot.dart)
and the callback from [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/03_externals_and_os.dart).
Save the snippet as `test/host_callback_test.dart` in an application with
`package:test` as a dev dependency, then run `dart test test/host_callback_test.dart`.

```dart
import 'package:dart_monty/dart_monty.dart';
import 'package:dart_monty/dart_monty_testing.dart';
import 'package:test/test.dart';

void main() {
  test('records the source and the actual host answer', () async {
    final session = FakeMontySession();
    try {
      session.willReturn(const MontyInt(2));
      expect(await session.feedRun('1 + 1'), const MontyInt(2));

      final callId = session.willCall('double_value', args: [const MontyInt(21)]);
      session.willReturn(const MontyInt(42));
      final result = await session.feedRun(
        'double_value(21)',
        externalLookup: {
          'double_value': ExternalFunction('double_value', (args, kwargs) {
            if (args case [MontyInt(:final value)] when kwargs.isEmpty) {
              return MontyInt(value * 2);
            }
            throw const ExternalException(PythonException.typeError, 'expected one integer');
          }),
        },
      );
      expect(result, const MontyInt(42));
      expect(session.feeds, ['1 + 1', 'double_value(21)']);
      final answer = session.answers.single;
      expect(answer.callId, callId);
      expect(answer.batch, isNull);
      expect(answer.answer, isA<ExternalReturnValue>().having(
        (result) => result.value, 'value', const MontyInt(42),
      ));
    } finally {
      await session.close();
    }
  });
}
```

Expected result: one passing test. `willReturn` queues the final result.
`willCall` invokes the real Dart callback through the shared session driver.
The `answers` assertion checks the callback's actual response independently
of the queued final result. `feeds` records submitted source in order.

## Choose a worker-backed test for Python behavior

The fake does not execute or type-check source. A queued result cannot prove
that a Python expression computes that result. Use a worker-backed session
for Python semantics, resource limits, serialization and host-object behavior.
See the [fake contract](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/fake_monty_session.dart) for supported
script events. Use a worker-backed session for transport checks.
