# Configure execution

`Monty` owns a worker pool. A checkout reserves one interpreter for a
`MontySession`, and each feed runs code in that session's namespace.
`Monty.withPool` and `Monty.withSession` close their resources after the
callback settles. Start with the [walkthrough](../getting-started/dart.md) for a
complete program.

| Scope | Configuration | Purpose |
|---|---|---|
| Pool | `backend`, `requestTimeout`, `minProcesses`, `maxProcesses`, `checkoutTimeout`, `maxCheckoutsPerWorker`, `workerLocation` | Backend, worker capacity, acquisition wait, worker retirement (1,000 checkouts by default, null disables), and worker location |
| Checkout | `limits`, `osPolicy`, `typeCheck`, `typeCheckStubs`, `typeCheckFormat`, `printFlushInterval`, `externalModules` | Execution budgets (`ResourceLimits`), OS defaults (`OsPolicy`), type checking and diagnostic format, print flushing, and importable host modules |
| Feed | `inputs`, `externalLookup`, `printCallback`, `mount`, `cwd`, `os`, `skipTypeCheck` | Data, host callbacks, output, mounts, OS handler, and type-check override |

Type-check diagnostics use `DiagnosticFormat`. Null selects `full`. Color
applies to `full` and `concise`. Assert message annotations default to 120
bytes, and zero disables them. A null print flush interval keeps the worker's
default. See [type-check feeds](../concepts/type-checking.md) for the format
list.

Native pools default to process workers. Browser pools default to Web Workers.
FFI requires an explicit feed or turn duration. Unsupported backend selections
raise `MontyBackendException` before acquisition. See
[deployment](../reference/deployment.md) and the [execution model](../concepts/security.md).

See [resource limits and OS defaults](../concepts/resource-limits.md) for
execution budgets, scope and defaults.

See the [`Monty` Dartdoc](https://pub.dev/documentation/dart_monty/latest/dart_monty/Monty-class.html)
for pool construction, checkout and scoped callbacks.

`checkoutTimeout` bounds the wait for pool capacity, independently of execution
duration limits. See [session configuration](sessions.md) for feeds and output.

## Pools allocate and reuse workers

One pool owns the workers, grows as concurrent checkouts need capacity, and
dedicates one worker to each session. Sessions can therefore run in parallel,
while one session serializes its turns on its worker. The pool reuses or retires
a worker after session close. A worker retires after 1,000 checkouts by default.
An explicit `maxCheckoutsPerWorker: null` disables retirement. Zero retires a
worker on its first release. Values outside `0..2^32 - 1` raise `ArgumentError`.
`MontyBackend.ffi` and `MontyBackend.ffiWasm` start with zero workers, even when
`minProcesses` is positive.

When retirement or worker death leaves the pool below `minProcesses`, a
background refill starts replacements. Failed starts and immediate idle deaths
of refill workers trigger exponential backoff from 100 ms up to 30 seconds.

[`Monty`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.1/lib/src/core/monty.dart) defines pool ownership, checkout,
cleanup, and the nested-checkout hazard. The
[`Monty.start`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.1/lib/src/core/monty.dart) defines sizing, waiting,
startup, request, and recycling limits.

A session's host module map answers Python imports and caches successful
module factories. See [host modules](host-modules.md).

## Costs

Each session holds one worker for its life, and every value crossing the worker
boundary is encoded and copied. Native consumers also need a worker executable
or the [native-worker build-hook opt-in](../reference/native-worker.md#build-hook).
Choose pool capacity and checkout deadlines for the application's concurrency.

## Use a separate checkout from a callback

Work inside a host callback needs a separate checkout
when it executes independent Python code.

Try it live: [multi-file script runner](https://runyaga.github.io/dart_monty/demos/index.html).

This adapts the callback in
[`03_externals_and_os.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.1/example/core/03_externals_and_os.dart)
and the independent sessions in
[`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.1/example/core/02_stateful.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((parent) async {
    final result = await parent.feedRun(
      'child_sum([10, 20, 12])',
      externalLookup: {
        'child_sum': ExternalFunction('child_sum', (args, kwargs) {
          if (args case [final MontyList items] when kwargs.isEmpty) {
            return pool.withSession(
              (child) => child.feedRun('sum(items)', inputs: {'items': items}),
              limits: const ResourceLimits(
                maxFeedDuration: Duration(seconds: 1),
              ),
            );
          }
          throw const ExternalException(
            PythonException.typeError,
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
`pool.withSession` throws `ReentrantPoolExhaustedError`, an `Exception`,
immediately instead of waiting for `checkoutTimeout`. An uncaught
`ReentrantPoolExhaustedError` reaches
Python as `Exception`, while `ExternalException(PythonException.typeError, ...)` selects
Python `TypeError`. Dart receives `MontyRuntimeError` if Python does not
catch it. `withSession` closes the child after its callback.

The child has an independent namespace. Supply its source, inputs, limits,
host functions, modules, and OS bindings explicitly. While the parent waits for the host callback's result, only the callback can
supply it. Starting another feed on the parent cannot. See
[session concurrency](sessions.md#coordinate-sessions-and-feeds).

## Close pool resources

`withPool` closes its pool. Pool close refuses new checkouts and closes idle workers.
Checked-out sessions remain the caller's responsibility.
