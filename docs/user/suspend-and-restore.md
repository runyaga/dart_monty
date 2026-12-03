# Suspend and restore execution

Use `feedRun` when Dart callbacks can answer host requests during the call.
Use `feedStart` to inspect or persist a suspension before answering it.
A dump records interpreter state as opaque bytes. A fresh session can restore
that state in another worker or process.

| Snapshot | Meaning | Next action |
|---|---|---|
| `MontyComplete` | Execution finished | Read `output` |
| `FunctionSnapshot` | A host function or OS call needs an answer | `resume` with `ExternalReturnValue` or `ExternalException`, or `resumeAuto` |
| `NameLookupSnapshot` | Python needs a host-provided name | `resume` with a value or null, or `resumeAuto` |
| `FutureSnapshot` | Python waits for pending asynchronous calls | `resume` with results keyed by call ID, or `resumeAuto` for live host coroutines |

A suspension resumes once. Each resume returns the next snapshot. A name
lookup and a function call can be separate suspensions. A general driver must
handle every snapshot kind that its program can produce.

## Drive a suspended feed

Follows [`04_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/04_session.dart), with lookup
handling from [`06_futures_and_lookups.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/06_futures_and_lookups.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    var snapshot = await session.feedStart(
      'double_value(21)',
      externalLookup: {
        'double_value': MontyHostFunction('double_value', (args, kwargs) {
          if (args case [MontyInt(:final value)] when kwargs.isEmpty) {
            return MontyInt(value * 2);
          }
          throw const ExternalException('TypeError', 'expected one integer');
        }),
      },
    );
    while (snapshot is! MontyComplete) {
      snapshot = switch (snapshot) {
        NameLookupSnapshot lookup => await lookup.resumeAuto(),
        FunctionSnapshot call => await call.resume(
          const ExternalReturnValue(MontyInt(42)),
        ),
        FutureSnapshot pending => await pending.resumeAuto(),
        MontyComplete done => done,
      };
    }
    print(snapshot.output.dartValue);
  }),
);
```

Output: `42`. This driver supplies the function result manually.
`FunctionSnapshot.resumeAuto` instead calls the feed's registered host
function or OS handler. A manual `resume(ExternalException(...))` raises
that Python exception at the suspension. An unknown exception type raises
`ArgumentError` before spending a manual snapshot. For OS calls,
`resumeNotHandled` supplies the sandbox's default refusal.

## Save an idle session

Follows [`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/02_stateful.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool((pool) async {
  final bytes = await pool.withSession((session) async {
    await session.feedRun('counter = 41');
    return session.dump();
  });
  await pool.withSession((session) async {
    await session.loadSession(bytes);
    print((await session.feedRun('counter + 1')).dartValue);
  });
}, maxProcesses: 1);
```

Output: `42`. `dump` leaves the original session unchanged. `withSession`
closes it here before the next checkout. `loadSession` accepts a between-feed
dump and replaces globals, script name, type-check settings, and working
directory. The receiving session must be fresh.

## Release the worker while a workflow waits

Follows [`05_suspend_and_restore.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/05_suspend_and_restore.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool((pool) async {
  final bytes = await pool.withSession((session) async {
    final call =
        await session.feedStart('approve("invoice") + 1') as FunctionSnapshot;
    print('waiting: ${call.functionName}');
    return call.dump();
  });
  await pool.withSession((session) async {
    final restored = await session.loadSnapshot(bytes) as FunctionSnapshot;
    final done =
        await restored.resume(
              const ExternalReturnValue(MontyInt(41)),
            )
            as MontyComplete;
    print(done.output.dartValue);
  });
}, maxProcesses: 1);
```

Output:

```text
waiting: approve
42
```

The original session closes after the dump, so the wait holds no worker.
`loadSnapshot` re-announces the saved suspension. `session.dump()` also works
while suspended. Use `loadSnapshot` for that mid-feed dump, and `loadSession`
for an idle dump. A wrong-kind load finishes the receiving session.

## Restore host bindings

Follows [`05_suspend_and_restore.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/05_suspend_and_restore.dart)
and [`20_host_dataclasses.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/20_host_dataclasses.dart).

Dumps omit mounts, overlay state, host-object registrations, and host
coroutines. Supply `mount`, `externalLookup`, `printCallback`, and `os` to
`loadSnapshot` as needed. Supply host modules at checkout. Supply named host
wrappers through the lookup when resumed code requests those names again.
The lookup map does not automatically rebind object identifiers already in
the dump. An unregistered object identifier
decodes to a proxy, and its method call raises Python `RuntimeError`.

A restored `FutureSnapshot` requires manual settlement through `resume`.
Use `pendingCallIds` to associate results with saved calls. The original Dart
futures are absent, so `resumeAuto` cannot recover them. See
[asynchronous host calls](../deep-dives/async-matrix.md) for settlement rules.

Dump bytes are trusted input. Store them unchanged and restore only from a
compatible producer. A corrupt payload raises `MontyRuntimeError` and leaves
a fresh receiving session usable. Compatibility depends on the payload as
well as the dump version. See [versioning](../reference/versioning.md).

## Inspect suspension positions

Follows [`16_step_debugger.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/16_step_debugger.dart).

```dart
import 'dart:convert';
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    const source = 'approve("invoice")';
    final call = await session.feedStart(source) as FunctionSnapshot;
    final SourceRange position = call.position;
    final bytes = utf8.encode(source);
    print(utf8.decode(bytes.sublist(position.start, position.end)));
    await call.resume(const ExternalReturnValue(MontyNone()));
  }),
);
```

Output: `approve("invoice")`. `SourceRange.start` is inclusive and `end` is
exclusive. Both are UTF-8 byte offsets, not Dart string indices. `filename`
is the worker's per-feed source name, separate from the session script name.
Keep source bytes with saved positions for debugger display. Empty or unknown
positions need an application fallback.

## Restore under destination limits

Follows [`17_restore_limits.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/17_restore_limits.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool((pool) async {
  final bytes = await pool.withSession(
    (session) async {
      await session.feedRun(
        'def depth(n):\n    return 0 if n == 0 else depth(n - 1)',
      );
      return session.dump();
    },
    limits: const ResourceLimits(maxRecursionDepth: 32),
  );
  await pool.withSession(
    (session) async {
      await session.loadSession(bytes);
      try {
        await session.feedRun('depth(16)');
      } on MontyRuntimeError catch (error) {
        print(error.exception.excType);
      }
      print((await session.feedRun('depth(2)')).dartValue);
    },
    limits: const ResourceLimits(maxRecursionDepth: 8),
  );
}, maxProcesses: 1);
```

Output: `RecursionError`, then `0`.

A dump can tighten destination limits, but cannot raise them. This applies to
memory, feed duration, turn duration, total sleep, garbage-collection
interval, recursion depth, and suspensions. For optional limits, an absent
value on one side keeps the other side's value. Absence on both sides means
unlimited memory, duration, or total sleep. Recursion and suspension limits
retain defaults when omitted. Garbage collection uses its default interval
on each side before taking the smaller interval.

Suspension and sleep counters restart at load. The re-announced suspension
consumes the receiving suspension budget. A zero suspension ceiling aborts
`loadSnapshot` with Python `RuntimeError`.

## Persist a workflow across process restarts

Follows [`18_durable_agent.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/18_durable_agent.dart).

Persist the dump together with application workflow identity, pending-call
identity, and external results. The example journals these records and uses
them to decide whether to execute or replay a host operation after restart.
Restore into a fresh session, rebind its host capabilities, and answer the
pending call from the recorded result.

The journal is application logic. A dump does not guarantee exactly-once
external effects. A crash between an external effect and its journal write
requires an application recovery policy, such as an idempotency key accepted
by the external service.
