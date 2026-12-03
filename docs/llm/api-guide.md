# API guide

Import `package:dart_monty/dart_monty.dart`. Two opt-in libraries exist:
`dart_monty_testing.dart` exports `FakeMontySession` and `FakeAnswer`, and
`unsafe_callback_file.dart` exports `CallbackFile`. The generated reference on
pub.dev lists every signature. This page lists the rules that the signatures
do not show.

## Run code

- `feedRun` answers host calls from the feed's `externalLookup`, `os` and
  `mount` arguments, and returns the final value. `feedStart` returns a
  snapshot for the caller to answer, and `resume` answers it once. See
  [suspend and restore](../user/suspend-and-restore.md).
- `externalLookup` belongs to one feed. Pass it on every feed that calls its
  functions, because a restored session does not keep it. Inputs bind first
  and win over a lookup name.
- A direct call to an undefined name suspends under `feedStart` as a
  `FunctionSnapshot` and needs no registration. The same call under `feedRun`
  raises Python `NameError` unless the feed registers the function. A bare
  reference or an assignment of an undefined name suspends as a
  `NameLookupSnapshot`.
- A callback returns `FutureOr<Object?>`. Supported Dart values convert,
  `null` becomes `None`, and a `MontyValue` passes through.
- Wrap a callback in `coroutine` when Python must `await` it. See [asynchronous host calls](../deep-dives/async-matrix.md).
- `checkout` and `withSession` take `scriptName` (default `main.py`),
  `ResourceLimits`, `OsPolicy`, `typeCheck` and `externalModules` for the
  whole session. `feedRun` takes `cwd`.

## Values

A `MontyValue` prints as its wrapper, such as `MontyInt(42)`, and `dartValue`
returns `42`. The complete conversion and printing table is in
[values](../user/values.md#conversion-and-printing-table).

- A Python `int` beyond magnitude `2^53` arrives as `MontyBigInt`.
- On dart2js an integral `double` converts to `MontyInt`. Pass an explicit
  `MontyFloat` to keep a Python `float`.
- Tagged-map and wrapper projections of `dartValue` cannot go back through
  `MontyValue.fromDart`. Pass the original `MontyValue` to Python.
- Python class instances arrive as `MontyClassProxy`. Expose Dart objects with
  `HostClass`, `ClassType` and `ClassInstance`. See
  [host classes](../user/host-classes.md).

## Defaults and limits

Recursion depth and suspensions default to `1000` and cannot be disabled.
Memory, feed duration, turn duration and total sleep are unlimited. See
[default limits](../user/api-reference.md#default-limits).

- `maxFeedDuration` excludes time spent suspended. `maxSuspensions` and
  `maxTotalSleep` span the whole checkout.
- `MontyBackend.ffi` needs a feed or turn duration, or checkout throws
  `MontyBackendException`.
- A restored dump combines its limits with the destination's and keeps the
  tighter one.
- `OsPolicy.sleepSystemMax` caps one system sleep at 10 seconds. `uncappedSleep`
  removes the cap. `DateTimePolicy`, `TimeZonePolicy` and `RandomStartPolicy`
  fix the clock, the zone and the random seed.

## Errors

The full contract for `ExternalException` is in
[error handling](../deep-dives/error-hierarchy.md#separate-host-failures-from-python-failures).

- `ExternalException(excType, message)` takes a positional `String?` message.
  An unknown `excType` throws `ArgumentError` from a manual `resume` and raises
  Python `Exception` from a live callback.
- Any other Dart throw raises Python `Exception` with its text.
- A host callback that requests a worker from its own full pool throws
  `ReentrantPoolExhaustedError` at once. It does not wait for
  `checkoutTimeout`.
- An interpreter limit raises `MontyRuntimeError` and leaves the session
  usable. `MontyCrashedError` finishes the session.

## Pitfalls

- An `OsHandler` declines a call by throwing `OsCallNotHandledException`
  synchronously. A future that fails with it raises Python `TypeError`, so an
  async handler cannot decline.
- `loadSnapshot` needs a suspended dump and `loadSession` needs an idle dump.
  The wrong kind throws `StateError` and finishes the receiving session.
- A dump omits mounts, host-object registrations and host coroutines. Supply
  them again when restoring.
- `closeBounded` returns an `InterpreterCloseReceipt`. `close` returns nothing.
- `SuspendedSnapshot` is the base of `FunctionSnapshot`, `NameLookupSnapshot`
  and `FutureSnapshot`. `FunctionSnapshot.resume` takes an `ExternalResult`.
  `FutureSnapshot.resume` takes a map of call ID to `ExternalSettledResult`,
  so `ExternalFuture` cannot settle a future.
- `PrintCallback` is the type of `printCallback`. `AbstractFile` is the base
  of `MemoryFile` and `CallbackFile`.
- `StatResult` builds the named tuple that a custom stat answer needs. An OS
  handler does not return a `StatResult` itself.
