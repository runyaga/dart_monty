# API guide

Import `package:dart_monty/dart_monty.dart`. Two opt-in libraries exist:
`dart_monty_testing.dart` exports `FakeMontySession` and `FakeAnswer`, and
`unsafe_callback_file.dart` exports `CallbackFile`. The generated reference on
pub.dev lists every signature. This page lists the rules that the signatures
do not show.

`FileContent` is the sealed base for file data. `TextFileContent` holds a
string, and `BytesFileContent` holds a `Uint8List`. Both types are exported by
`dart_monty.dart` and `unsafe_callback_file.dart`.

## Run code

- `feedRun` answers host calls from the feed's `externalLookup`, `os` and
  `mount` arguments, and returns the final value. `feedStart` returns a
  snapshot for the caller to answer, and `resume` answers it once. See
  [suspend and restore](../concepts/snapshots.md#resume-a-snapshot-once).
- `externalLookup` belongs to one feed. Pass it on every feed that calls its
  functions, because a restored session does not keep it. Inputs bind first
  and win over a lookup name.
- See [undefined names](../concepts/host-functions.md#undefined-names) for direct calls and bare-name lookup.
- `ExternalFunction` wraps a Dart callback. The callback returns
  `FutureOr<Object?>`. Supported Dart values convert, `null` becomes `None`,
  and a `MontyValue` passes through.
- Wrap a callback in `coroutine` when Python must `await` it. See [asynchronous host calls](../concepts/async-host-calls.md).
- `checkout` and `withSession` take `scriptName` (default `main.py`),
  `ResourceLimits`, `OsPolicy`, `typeCheck` and `externalModules` for the
  whole session. `feedRun` takes `cwd`.

See [type checking](../concepts/type-checking.md) for `typeCheckStubs`,
`typeCheckFormat`, `skipTypeCheck` and `MontyTypingError`.

## Values

See [values](../concepts/values.md#conversion-and-printing-table) for projections,
printing, numeric boundaries and round-trip restrictions.

## Defaults and limits

See [resource limits](../concepts/resource-limits.md#defaults) for defaults,
null semantics, scope and FFI duration requirements.

| Name | Kind | Description |
| --- | --- | --- |
| [`DateTimePolicy`](https://pub.dev/documentation/dart_monty/latest/dart_monty/DateTimePolicy-class.html) | class | Selects the session clock: system, host-delegated or fixed. |
| [`ProcessTimeMode`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ProcessTimeMode.html) | enum | Selects what `time.process_time()` reports: zero or elapsed. |
| [`RandomStartPolicy`](https://pub.dev/documentation/dart_monty/latest/dart_monty/RandomStartPolicy-class.html) | class | Selects the session's initial random state. |
| [`SleepMode`](https://pub.dev/documentation/dart_monty/latest/dart_monty/SleepMode.html) | enum | Selects `time.sleep()` handling: system clock, OS call or no wait. |
| [`TimeZonePolicy`](https://pub.dev/documentation/dart_monty/latest/dart_monty/TimeZonePolicy-class.html) | class | Selects the session's local timezone. |
| [`maxTotalFileBytesDefault`](https://pub.dev/documentation/dart_monty/latest/dart_monty/maxTotalFileBytesDefault.html) | constant | Default cap on total `MemoryFile` content in an `OSAccess`: 50,000,000 UTF-8 bytes. |
| [`uncappedSleep`](https://pub.dev/documentation/dart_monty/latest/dart_monty/uncappedSleep.html) | constant | Disables the system sleep cap in `OsPolicy`. |

## Errors

The full contract for `ExternalException` is in
[error handling](../api/errors.md#externalexception).

- A host callback that requests a worker from its own full pool throws
  `ReentrantPoolExhaustedError` at once. It implements `Exception` and does
  not wait for `checkoutTimeout`.
- An interpreter limit raises `MontyRuntimeError` and leaves the session
  usable. `MontyCrashedError` finishes the session.

## Pitfalls

- An `OsHandler` declines a call by throwing `OsCallNotHandledException`
  synchronously. A future that fails with it raises Python `TypeError`, so an
  async handler cannot decline.
- `loadSnapshot` needs a suspended dump and `loadSession` needs an idle dump.
  The wrong kind throws `MontyRuntimeError` and finishes the receiving session.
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
