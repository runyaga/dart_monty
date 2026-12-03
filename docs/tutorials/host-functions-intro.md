# Validate and answer host calls

`MontyHostFunction` exposes a Dart callback to Python. It receives positional
arguments as a list and keyword arguments as a map of `MontyValue` objects.
The callback validates them and returns `FutureOr<Object?>`. Ordinary Dart
values convert to Python values, null becomes `None`, and `MontyValue` results
pass through. An unconvertible result raises Python `TypeError`.

Python integers arrive as `MontyInt` and strings as `MontyString`. A call with
no arguments passes an empty list and an empty map. `.dartValue` unwraps a
`MontyValue` to a Dart value, so `print` shows `42` and not `MontyInt(42)`. See
[getting started](../user/getting-started.md) and [values](../user/values.md).

## Validate positional and keyword arguments

This follows [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/03_externals_and_os.dart),
with argument validation from [15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/15_host_module.dart).
The callback accepts one integer and an optional integer `factor` keyword.
`TypeError` and `str` are Python built-ins provided by the runtime.
`Monty.withPool` and `pool.withSession` await their callbacks, and `withSession`
closes its session when the callback finishes. See the
[Execution API](../user/api-reference.md) for configuration and resource limits.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final functions = {
      'scale': MontyHostFunction('scale', (args, kwargs) {
        final factor = kwargs['factor'] ?? const MontyInt(2);
        if (args case [MontyInt(:final value)]
            when factor is MontyInt &&
                kwargs.keys.every((key) => key == 'factor')) {
          return MontyInt(value * factor.value);
        }
        throw const ExternalException(
          'TypeError',
          'scale expects one integer and an optional integer factor',
        );
      }),
    };
    final result = await session.feedRun(
      'scale(14, factor=3)',
      externalLookup: functions,
    );
    print(result.dartValue);
    final error = await session.feedRun(
      "try:\n    scale('bad')\n"
      'except TypeError as error:\n    message = str(error)\nmessage',
      externalLookup: functions,
    );
    print(error.dartValue);
  }),
);
```

Output:

```text
42
scale expects one integer and an optional integer factor
```

See the [`ExternalException` contract](../deep-dives/error-hierarchy.md#separate-host-failures-from-python-failures)
for how a throw reaches Python and Dart.

## Return a Dart future

This follows [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/03_externals_and_os.dart).
An ordinary host callback, without coroutine dispatch, can perform asynchronous
Dart work. The driver awaits its future before returning the value to Python,
so Python calls it without `await`. This example returns a constant through a
Dart future and does not await an external operation.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun(
      'answer()',
      externalLookup: {
        'answer': MontyHostFunction('answer', (args, kwargs) async {
          if (args.isNotEmpty || kwargs.isNotEmpty) {
            throw const ExternalException('TypeError', 'answer takes no arguments');
          }
          return const MontyInt(42);
        }),
      },
    );
    print(result.dartValue);
  }),
);
```

Output: `42`. Use [coroutine dispatch](../deep-dives/async-matrix.md) when Python
must await the callback or combine calls with `asyncio.gather`.

## Host dispatch

`externalLookup` belongs to one feed. Supply the callback map on every feed
that calls its functions, even when Python retains a function binding from an
earlier feed. A bare unresolved name uses the lookup key as its binding and
call name. [Inputs](inputs-and-sub-scripts.md) bind globals before lookup, so they take precedence.
A plain lookup value becomes a Python global when the name resolves. A call to
an unregistered name is described under
[host calls without registration](../user/suspend-and-restore.md#host-calls-without-registration).

Dotted function names route through the session's `externalModules` map.
Use [host modules](../reference/host-modules.md) for importable groups of values
and functions shared across feeds. Feeds receive their mounts and OS handler
explicitly too.

`feedRun` drives dispatch. In these examples, the final Python expression
provides its `MontyValue` result, including `message` after the `try`/`except`.
`feedStart` exposes [snapshots for manual answers](../user/suspend-and-restore.md). A print callback receives ordered stdout and
stderr fragments. See [Execution API](../user/api-reference.md) for output
capture and [asynchronous calls](../deep-dives/async-matrix.md) for manual settlement.
