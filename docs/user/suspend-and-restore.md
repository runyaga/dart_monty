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

In these examples, the final Python expression of a feed becomes its output,
represented by a `MontyValue`. Python `42` becomes `MontyInt(42)` and its
`dartValue` is the Dart integer `42`. The assignment-only feed `counter = 41`
returns `MontyNone()`, representing Python `None`. See the
[conversion and printing table](values.md#conversion-and-printing-table).

A suspension resumes once. Each resume returns the next snapshot. A name
lookup and a function call can be separate suspensions. A general driver must
handle every snapshot kind that its program can produce.

## Host calls without registration

A direct call to an undefined global name suspends under `feedStart` as a
`FunctionSnapshot` named after that call, without registering it in
`externalLookup`. The host supplies the return value or raises an exception
through `resume`. Under `feedRun`, the same call raises `NameError` unless a
host function is registered. A bare reference or an assignment of an undefined
name suspends as a `NameLookupSnapshot` instead. See
[host functions](../tutorials/host-functions-intro.md) for registering Dart
callbacks through `externalLookup` and `MontyHostFunction`.

## Drive a suspended feed

Follows [`04_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/04_session.dart), with lookup
handling from [`06_futures_and_lookups.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/06_futures_and_lookups.dart).

Try it live: [resumable sorting visualizer](https://runyaga.github.io/dart_monty/demos/index.html).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    var snapshot = await session.feedStart('double_value(21)');
    // Answer the unregistered call manually.
    const manualAnswer = MontyInt(42);
    while (snapshot is! MontyComplete) {
      snapshot = switch (snapshot) {
        final NameLookupSnapshot lookup => await lookup.resumeAuto(),
        final FunctionSnapshot call => await call.resume(
          const ExternalReturnValue(manualAnswer),
        ),
        final FutureSnapshot pending => await pending.resumeAuto(),
        final MontyComplete done => done,
      };
    }
    print(snapshot.output.dartValue);
  }),
);
```

Output: `42`. This driver supplies the function result manually. This feed
produces a `FunctionSnapshot` for `double_value(21)`, then a `MontyComplete`
after the manual answer. The lookup and future branches illustrate general
driver handling and this feed does not exercise them.
`FunctionSnapshot.resumeAuto` instead calls the feed's registered host
function or OS handler. With configured host modules and type checking, module
imports and stub requests can arrive as OS `FunctionSnapshot`s named `import`
and `import_stubs`. `resumeAuto()` supplies the configured module values and
stubs, as shown in
[`18_durable_agent.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/18_durable_agent.dart).
A manual `resume(ExternalException(...))` raises
that Python exception at the suspension. See the
[`ExternalException` contract](../deep-dives/error-hierarchy.md#separate-host-failures-from-python-failures)
for unknown types. For OS calls,
`resumeNotHandled` supplies the sandbox's default refusal.

## Save an idle session

Follows [`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/02_stateful.dart).

Try it live: [portable snapshots](https://runyaga.github.io/dart_monty/demos/index.html).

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

Follows [`05_suspend_and_restore.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/05_suspend_and_restore.dart).
`approve` has no definition, so the direct call suspends as a
`FunctionSnapshot` for the host to answer
([host calls without registration](#host-calls-without-registration)).

Try it live: [AI agent sandbox](https://runyaga.github.io/dart_monty/demos/index.html).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool((pool) async {
  final bytes = await pool.withSession((session) async {
    final snapshot = await session.feedStart('approve("invoice") + 1');
    if (snapshot case FunctionSnapshot(
      args: [MontyString(value: final item)],
    )) {
      print('waiting: ${snapshot.functionName}($item)');
      return snapshot.dump();
    }
    throw StateError(
      'expected FunctionSnapshot with one string, got $snapshot',
    );
  });
  await pool.withSession((session) async {
    final restored = await session.loadSnapshot(bytes);
    if (restored case FunctionSnapshot(
      args: [MontyString(value: final item)],
    )) {
      // Host approval result for the invoice. Python adds 1 to it.
      const approvedAmount = MontyInt(41);
      print(
        'resuming: ${restored.functionName}($item) -> ${approvedAmount.value}',
      );
      final next = await restored.resume(
        const ExternalReturnValue(approvedAmount),
      );
      if (next case MontyComplete(:final output)) {
        print(output.dartValue);
      } else {
        throw StateError('expected MontyComplete, got $next');
      }
    } else {
      throw StateError(
        'expected FunctionSnapshot with one string, got $restored',
      );
    }
  });
}, maxProcesses: 1);
```

Output:

```text
waiting: approve(invoice)
resuming: approve(invoice) -> 41
42
```

The original session closes after the dump, so the wait holds no worker.
`loadSnapshot` re-announces the saved suspension. `session.dump()` also works
while suspended. Use `loadSnapshot` for that mid-feed dump, and `loadSession`
for an idle dump. A wrong-kind load finishes the receiving session.

## Restore host bindings

Rebinding modules across a restore appears in
[`18_durable_agent.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/18_durable_agent.dart).
See [values and host objects](values.md#expose-a-dart-object) for `ClassInstance`
and `HostClass` registration.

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

Follows [`16_step_debugger.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/16_step_debugger.dart).

```dart
import 'dart:convert';

import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    const source = 'approve("invoice")';
    final snapshot = await session.feedStart(source);
    if (snapshot is! FunctionSnapshot) {
      throw StateError('expected FunctionSnapshot, got $snapshot');
    }
    final position = snapshot.position;
    final bytes = utf8.encode(source);
    print(utf8.decode(bytes.sublist(position.start, position.end)));
    await snapshot.resume(const ExternalReturnValue(MontyNone()));
  }),
);
```

Output: `approve("invoice")`. `SourceRange.start` is inclusive and `end` is
exclusive. Both are UTF-8 byte offsets, not Dart string indices. `filename`
is the worker's per-feed source name, separate from the session script name.
Keep source bytes with saved positions for debugger display. Empty or unknown
positions need an application fallback.

## Restore under destination limits

Follows [`17_restore_limits.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/17_restore_limits.dart).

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

Output: `RecursionError`, then `0`. The recursion failure ends that feed and
leaves the restored `depth` definition available, so the next feed evaluates
`depth(2)` in the same session.

Restore takes the stricter limit from the dump and the destination checkout.
Above, the destination limit of `8` tightens the dump limit of `32`. A dump
with a tighter limit restricts a looser destination in the same way. This
applies to
memory, feed duration, turn duration, total sleep, garbage-collection
interval, recursion depth, and suspensions. For optional limits, an absent
value on one side keeps the other side's value. Absence on both sides means
unlimited memory, duration, or total sleep. Omitted recursion and
suspension limits use defaults of `1000` each before combination with the
dump's limits. See [default limits](api-reference.md#default-limits). Garbage collection uses its default interval
on each side before taking the smaller interval.

Suspension and sleep counters restart at load. The re-announced suspension
consumes the receiving suspension budget. A zero suspension ceiling aborts
`loadSnapshot` with Python `RuntimeError`.

## Persist a workflow across process restarts

Follows [`18_durable_agent.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/18_durable_agent.dart).

Persist the dump together with application workflow identity, pending-call
identity, and external results. The example journals these records and uses
them to decide whether to execute or replay a host operation after restart.
Restore into a fresh session, rebind its host capabilities, and answer the
pending call from the recorded result.

The journal is application logic. A dump does not guarantee exactly-once
external effects. A crash between an external effect and its journal write
requires an application recovery policy, such as an idempotency key accepted
by the external service.
