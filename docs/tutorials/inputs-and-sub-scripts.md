# Pass inputs and run independent work

Use named inputs to bind Python globals. Chain results directly as
`MontyValue` objects. Work inside a host callback needs a separate checkout
when it executes independent Python code.

## Bind inputs and chain results

Follows [`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/01_one_shot.dart) and
[`example.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/example.dart).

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
precedence over `externalLookup`. Globals persist between feeds in one
session. See [values](../user/values.md) for conversion rules.

## Use a separate checkout from a callback

This adapts the callback in
[`03_externals_and_os.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/03_externals_and_os.dart)
and the independent sessions in
[`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/02_stateful.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((parent) async {
    final result = await parent.feedRun(
      'child_sum([10, 20, 12])',
      externalLookup: {
        'child_sum': MontyHostFunction('child_sum', (args, kwargs) async {
          if (args.length != 1 ||
              kwargs.isNotEmpty ||
              args.single is! MontyList) {
            throw const ExternalException(
              'TypeError',
              'child_sum takes one list',
            );
          }
          return pool.withSession(
            (child) =>
                child.feedRun('sum(items)', inputs: {'items': args.single}),
            limits: const ResourceLimits(maxFeedDuration: Duration(seconds: 1)),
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

Output: `42`. The parent retains its worker while its callback waits. Capacity
must cover both sessions. With one available worker, the child waits until
`checkoutTimeout` expires. `withSession` closes the child after its callback.

The child has an independent namespace. Supply its source, inputs, limits,
host functions, modules, and OS bindings explicitly. Another feed on the
parent cannot answer its pending suspension. See
[session concurrency](../deep-dives/session-concurrency.md).
