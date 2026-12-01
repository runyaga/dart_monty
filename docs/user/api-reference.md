# Configure execution

`Monty` owns a worker pool. A checkout reserves one interpreter for a
`MontySession`, and each feed runs code in that session's namespace.
`Monty.withPool` and `Monty.withSession` close their resources after the
callback settles. Start with the [walkthrough](getting-started.md) for a
complete program.

| Scope | Configuration | Purpose |
|---|---|---|
| Pool | `backend`, `requestTimeout`, `maxProcesses`, `checkoutTimeout`, `workerLocation` | Backend, worker capacity, acquisition wait, and worker location |
| Checkout | `ResourceLimits`, `OsPolicy`, `typeCheck`, `printFlushInterval`, `externalModules` | Execution budgets, OS defaults, type checking, and importable host modules |
| Feed | `inputs`, `externalLookup`, `printCallback`, `mount`, `cwd`, `os`, `skipTypeCheck` | Data, host callbacks, output, mounts, OS handler, and type-check override |

Native pools default to process workers. Browser pools default to Web Workers.
FFI requires an explicit feed or turn duration. Unsupported backend selections
raise `MontyBackendException` before acquisition. See
[deployment](deployment.md) and the [execution model](../reference/execution-model.md).

## Bound execution and set OS defaults

Follows [`09_session_settings.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/09_session_settings.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession(
    (session) async {
      final result = await session.feedRun('''
import datetime, time
start = time.time()
time.sleep(30)
(str(datetime.datetime.now()), time.time() - start, sum(range(10)))
''');
      print(result.dartValue);
    },
    limits: const ResourceLimits(
      maxFeedDuration: Duration(seconds: 1),
      maxMemory: 4 << 20,
      maxRecursionDepth: 50,
      maxSuspensions: 20,
    ),
    osPolicy: OsPolicy(
      datetime: DateTimePolicy.fixed(DateTime.utc(2030, 1, 2, 3, 4, 5)),
      timezone: TimeZonePolicy.utc(),
      sleep: 'zero',
      randomStart: RandomStartPolicy.seeded(RandomSeed.integer(BigInt.from(42))),
    ),
  ),
  maxProcesses: 2,
  checkoutTimeout: const Duration(seconds: 5),
);
```

Output: `[2030-01-02 03:04:05, 0.0, 45]`.

`maxFeedDuration` excludes suspension time. `maxTurnDuration` bounds a feed
or resume turn. `maxSuspensions` and `maxTotalSleep` apply across the entire
checkout. Host calls, name lookups, and future-resolution waits consume the
suspension budget. `gcInterval` sets the allocation interval between garbage
collections.

The OS policy fixes the clock and timezone, selects sleep behavior, and seeds
random generation. It grants no filesystem access. Supply files through
[OS handlers or mounts](../reference/os-access.md). `sleepSystemMax` caps one
system sleep: null keeps the 10-second default, and `uncappedSleep` removes
the cap.

Interpreter limit errors raise `MontyRuntimeError` and leave the session
usable. Allocator termination and duration backstops finish the session.
See [failure handling](../deep-dives/error-hierarchy.md) before retrying work.

## Type-check feeds

Follows [`13_type_check.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/13_type_check.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession(
    (session) async {
      final result = await session.feedRun(
        'total: float = fetch_price("A1") * 2\ntotal',
        externalLookup: {
          'fetch_price': MontyHostFunction(
            'fetch_price',
            (_, _) => const MontyFloat(9.5),
          ),
        },
      );
      print(result.dartValue);
      try {
        await session.feedRun('fetch_price(42)');
      } on MontyTypingError catch (error) {
        print(
          error.display().isNotEmpty
              ? 'type check rejected feed'
              : 'no diagnostics',
        );
      }
      final unchecked = await session.feedRun('total', skipTypeCheck: true);
      print(unchecked.dartValue);
    },
    typeCheck: true,
    typeCheckStubs: 'def fetch_price(sku: str) -> float: ...',
    typeCheckFormat: 'concise',
  ),
);
```

Output:

```text
19.0
type check rejected feed
19.0
```

The checker sees definitions from earlier feeds. `typeCheckStubs` describes
host-provided names, including inputs and functions. Stubs supply types, not
implementations. A rejected feed throws `MontyTypingError` before its code
runs and leaves the session usable. `display()` returns worker diagnostics
in the configured format. `skipTypeCheck` bypasses the check for one feed.
See [host module stubs](../reference/host-modules.md) for imports.

## Capture Python output

Follows [`11_print_callback.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/11_print_callback.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final text = CollectString(maxBytes: 1024);
    await session.feedRun(
      'print("hello")\nprint("world")',
      printCallback: text.call,
    );
    print(text.output.trimRight());
    final streams = CollectStreams(maxBytes: 1024);
    await session.feedRun(
      'import sys\nprint("out")\nprint("err", file=sys.stderr)',
      printCallback: streams.call,
    );
    for (final (stream, fragment) in streams.output) {
      print('$stream: ${fragment.trimRight()}');
    }
  }),
);
```

Output:

```text
hello
world
stdout: out
stderr: err
```

`printCallback` receives ordered `(stream, text)` fragments. A fragment can
contain several lines. A callback's future completes before the next fragment
is delivered. Without a callback, output goes to native standard streams or
the browser console. `Monty.checkout(printFlushInterval:)` configures print
flushing.

Process workers can stream output within a turn. Browser and FFI workers
buffer it until the turn completes. A long uninterrupted turn on those
backends cannot report live progress through this callback. Collectors cap
retained UTF-8 bytes with `maxBytes`. `CollectStreams` also charges 64 bytes
per fragment. Overflow raises `MontyRuntimeError`
with `MemoryError`. A collector cap does not bound worker-side buffering.

## Choose automatic or manual execution

`feedRun` answers host interactions and returns the final value. `feedStart`
returns completion or a suspension for the caller to answer. See
[suspension and restoration](suspend-and-restore.md) for manual driving,
`dump`, `loadSession`, and `loadSnapshot`.

Supply `MontyHostFunction` values through each feed's `externalLookup`.
Its const unnamed constructor accepts a callback returning
`FutureOr<Object?>`. `fn` converts Dart results and validates them for direct
calls. Methods and OS handlers share this return contract. Fields, properties,
class attributes and the `convertValue` callback supplied to `ClassType`
return `Object?`. The conversion hook also accepts nullable input. Null becomes
Python `None`, existing `MontyValue` objects pass through, and unconvertible
results raise Python `TypeError`.
Checkout's live `externalModules` map holds modules or lazy factories.
Successful factories cache per session. Failed factories retry on the next
request. See [host functions](../tutorials/host-functions-intro.md) and
[host modules](../reference/host-modules.md).

Each feed accepts mounts, cwd, and an OS callback. `OSAccess.call` serves
memory files. `DirectorySource` and `MountDir.fromSource` supply directory
capabilities on all three transports. Native `MountDir` capabilities expose
host directories. Mount overlays and write budgets end with each feed.

Pool close refuses new checkouts and closes idle workers. Callers close their
checked-out sessions. See [concurrency](../deep-dives/session-concurrency.md)
for active work and close behavior.

Import `package:dart_monty/dart_monty.dart` for the supported API.
`dart_monty_testing.dart` exports `FakeMontySession`, `FakeAnswer` and the types
in their public signatures for [host-side tests](../reference/fake-session.md).
