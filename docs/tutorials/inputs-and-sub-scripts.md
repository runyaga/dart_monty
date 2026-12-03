# Pass inputs and run independent work

Use named inputs to bind Python globals. Chain results directly as
`MontyValue` objects. Work inside a host callback needs a separate checkout
when it executes independent Python code.

## Bind inputs and chain results

Each feed below returns its final Python expression as a `MontyValue`, and
`.dartValue` unwraps it to a Dart value. See
[getting started](../user/getting-started.md).
`sum` is a Python built-in provided by the runtime.
`Monty.withPool` and `pool.withSession` await their callbacks, and `withSession`
closes its session when the callback finishes. See the
[Execution API](../user/api-reference.md) for configuration and resource limits.

Follows [`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/01_one_shot.dart) and
[`example.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/example.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final total = await session.feedRun(
      'sum(items)',
      inputs: {
        'items': MontyValue.fromDart([10, 20, 12]),
      },
    );
    final result = await session.feedRun('total * 2', inputs: {'total': total});
    print(result.dartValue);
    print((await session.feedRun('items[0]')).dartValue);
  }),
);
```

Output: `84`, then `10`. Inputs bind globals before execution and take
precedence over [`externalLookup`](host-functions-intro.md). Globals persist
between feeds in one session. Supplying `total` on the second feed leaves the
earlier `items` binding intact. `MontyValue.fromDart` converts the Dart integer
list to a Python list. The separate Python list literal in the next example
reaches its host callback as a `MontyList`.
`.dartValue` exposes numeric results as Dart integers. See
[values](../user/values.md) for conversion rules.

## Use a separate checkout from a callback

Try it live: [multi-file script runner](https://runyaga.github.io/dart_monty/demos/index.html).

This adapts the callback in
[`03_externals_and_os.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/03_externals_and_os.dart)
and the independent sessions in
[`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/02_stateful.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((parent) async {
    final result = await parent.feedRun(
      'child_sum([10, 20, 12])',
      externalLookup: {
        'child_sum': MontyHostFunction('child_sum', (args, kwargs) {
          if (args case [final MontyList items] when kwargs.isEmpty) {
            return pool.withSession(
              (child) => child.feedRun('sum(items)', inputs: {'items': items}),
              limits: const ResourceLimits(
                maxFeedDuration: Duration(seconds: 1),
              ),
            );
          }
          throw const ExternalException(
            'TypeError',
            'child_sum takes one list',
          );
        }),
      },
    );
    print(result.dartValue);
  }),
  maxProcesses: 2,
  checkoutTimeout: const Duration(seconds: 5),
);
```

`externalLookup` supplies the Dart callback for Python `child_sum`. The runtime
passes positional arguments in `args` and keyword arguments in `kwargs`,
wrapped as `MontyValue` objects. It awaits the callback's future and uses the
returned value as the Python call's result.

Output: `42`. The parent retains its worker while its callback waits. Capacity
must cover both sessions. If the same pool has no free worker, the callback's
`pool.withSession` throws `ReentrantPoolExhaustedError` immediately instead of
waiting for `checkoutTimeout`. An uncaught `ReentrantPoolExhaustedError` reaches
Python as `Exception`, while `ExternalException('TypeError', ...)` selects
Python `TypeError`. Dart receives `MontyRuntimeError` if Python does not
catch it. `withSession` closes the child after its callback.

The child has an independent namespace. Supply its source, inputs, limits,
host functions, modules, and OS bindings explicitly. While the parent waits for the host callback's result, only the callback can
supply it. Starting another feed on the parent cannot. See
[session concurrency](../deep-dives/session-concurrency.md).
