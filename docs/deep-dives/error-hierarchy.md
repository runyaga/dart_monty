# Handle execution failures

Interpreter and worker failures throw values of the sealed `MontyError` class,
whose four subtypes support exhaustive switches, as shown in
[`08_all_errors.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/08_all_errors.dart).
Inspect the subtype before deciding whether to reuse a session. A `MontyError`
catch does not cover Dart `ArgumentError`, `StateError`,
`MontyBackendException`, or `TimeoutException`. Conversion failures can be
either `MontyError` values or Dart errors, as described at the end of this
page.

For installation and supported platforms, see
[getting started](../user/getting-started.md). For pool and session options,
see [configure execution](../user/api-reference.md).

| Failure | Diagnostic fields | Session outcome and action |
|---|---|---|
| `MontySyntaxError` | `exception`, `traceback`, `display()` | Usable. Correct the source |
| Ordinary `MontyRuntimeError` | `exception`, `traceback`, `display()` | Usable. Handle the Python exception |
| Interpreter resource limit | `MontyRuntimeError` with `exception` identifies `MemoryError`, `TimeoutError`, `RecursionError`, or `RuntimeError` for an exhausted `maxSuspensions` | Worker remains alive. Recovery depends on retained allocations and exhausted checkout budgets. Reduce work or choose appropriate limits for a new checkout |
| Worker allocator termination | `MontyRuntimeError`, `MemoryError`, termination message, empty traceback | Finished. Close it and acquire a replacement |
| `MontyTypingError` | `display()`. `exception` is an empty `TypeError` placeholder | Usable. The rejected feed does not run |
| `MontyCrashedError` | `exception`, `timedOut`, `exitStatus` | Finished. Close it and acquire a replacement |
| `ReentrantPoolExhaustedError` | `ReentrantPoolExhaustedError` inside the callback. If the callback does not catch it, Python sees `Exception` and the feed throws `MontyRuntimeError` | Unchanged. A host callback checked out from its own full pool. Use a pool with spare workers or check out outside the callback. See [session concurrency](session-concurrency.md) |
| `StateError`, `ArgumentError` | Dart error message | Correct API use. These types alone do not establish session health |

## Catch and format Python errors

Follows [`08_all_errors.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/08_all_errors.dart).

`Monty.withPool` supplies the pool to its callback. `withSession` checks out a
worker with fresh Python state and supplies the session. Both await their
callbacks and clean up afterward. Closing a session discards its Python state,
and closing the pool shuts down its workers. Omitted settings take the
[defaults](../user/getting-started.md#defaults-used-in-these-examples), with
`scriptName` set to `main.py` and type checking off.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    try {
      await session.feedRun('1 / 0');
    } on MontyRuntimeError catch (error) {
      if (error.exception.excType != 'ZeroDivisionError') {
        rethrow;
      }
      print(error.display('type-msg'));
      print('has traceback: ${error.traceback.isNotEmpty}');
    }
    print((await session.feedRun('6 * 7')).dartValue);
  }),
);
```

Output:

```text
ZeroDivisionError: division by zero
has traceback: true
42
```

`feedRun` returns the value of the script's last expression as a
`MontyValue`. Printing it shows the wrapper, such as
`MontyInt(42)`, and `.dartValue` prints the Dart value `42`. See
[how results print](../user/getting-started.md#how-results-print).

For syntax and runtime errors, `exception.excType` and `exception.message`
carry the Python type and text. The `exception` of a `MontyTypingError` is
an empty `TypeError` placeholder, so use `display()` or `toString()` for its
diagnostics. The `exception` of a `MontyCrashedError` holds a synthetic
`RuntimeError` and the crash message. Syntax and runtime errors accept `display('traceback')`,
`display('type-msg')`, and `display('msg')`. `'msg'` renders only the message,
`'type-msg'` adds the exception type, and the default `'traceback'` renders the
frames followed by type and message. Syntax-error `toString()` renders only its
message, and runtime-error `toString()` includes type and message. `Frame`
entries are outermost first, with one-based line and column positions,
`filename`, `functionName`, and `sourceLine`. `functionName` and `sourceLine`
are nullable. The worker names feeds `<python-input-0>`, `<python-input-1>`,
and so on within each session. `MontyTypingError.display()` returns its
rendered diagnostics, takes no format argument, and uses `scriptName`, which
defaults to `main.py`. Type checking is enabled with
`withSession(typeCheck: true)`. It runs before execution, so a rejected feed
does not run and its assignments do not apply.

## Distinguish limits from worker death

Follows [`09_session_settings.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/09_session_settings.dart)
for interpreter limits and
[`08_all_errors.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/08_all_errors.dart)
for a request-timeout kill. Neither example demonstrates allocator termination.

An interpreter `ResourceLimits.maxMemory` failure raises Python `MemoryError`
and leaves the worker alive. Inside a function, the error carries a traceback
and unwinding frees local allocations. At module level, its traceback can be
empty and globals can remain allocated past the limit, so later feeds fail
until that memory is released. `maxSuspensions` and `maxTotalSleep` accumulate
across the checkout and do not reset between feeds. Exhausting them leaves the
worker alive, and feeds that need no suspensions still run. Worker allocator termination exits with code 65,
raises `MontyRuntimeError` with `MemoryError`, and finishes the session. Its
message is `the worker exceeded its memory limit and was terminated`, with
no traceback. An empty traceback alone does not identify worker termination.
Interpreter feed timeouts, module-level memory failures, host conversion
errors and print collector overflow can also lack one. Identify allocator
termination by its `MemoryError` and the termination message above.

A pool `requestTimeout`, duration backstop (`feedDurationLimitGrace` or
`turnDurationLimitGrace`), dead worker, or protocol violation raises
`MontyCrashedError` and finishes the session. `timedOut` identifies a deadline
kill. `exitStatus` contains an OS exit status when available and is null for
deadline kills, signal deaths, browser workers and in-process transports. Core performs no
application replay. See the [execution model](../reference/execution-model.md)
for transport isolation and cooperative FFI limits.

## Separate host failures from Python failures

Follows [`03_externals_and_os.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/03_externals_and_os.dart).

This section is the contract for `ExternalException(excType, message)`.
Other pages link here.

- `excType` names a Python exception type known to upstream Monty, such as
  `ValueError`. `message` is a required positional `String?`. Pass `null` for
  no message. The exception text is then empty, or `None` for `SyntaxError`.
- A callback, OS handler or coroutine that throws a known `excType` raises
  that Python exception at the call. `str()` of it is the message, and Python
  can catch it by type. If it escapes, the feed raises `MontySyntaxError` in
  Dart for `SyntaxError` and `MontyRuntimeError` for every other type.
- A thrown `ExternalException` with an unknown `excType` raises plain Python
  `Exception`. Its text is the validation error.
- Passing an unknown `excType` to a manual `resume` throws `ArgumentError`
  before the snapshot is spent. See
  [suspension handling](../user/suspend-and-restore.md).
- Any other Dart throw raises Python `Exception` with its text. Python
  refusals keep their Python type, a future that declines an OS call raises
  `TypeError`, and `TransportFeatureNotYetSupportedException` raises
  `NotImplementedError`.
- `json.JSONDecodeError` and `tomllib.TOMLDecodeError` are the only types
  that carry attributes. They are string `msg` and `doc`, and non-negative
  integer `pos`, `lineno` and `colno`. A `doc` over 64 KiB is omitted. A
  missing or mistyped value drops the attributes. If that error then escapes
  to Dart, `display()` keeps the decode-error type and message, and
  `exception.excType` is `ValueError` (`lib/src/protocol/raised_record.dart:407`).

An OS callback can throw `OsCallNotHandledException` synchronously to decline
an operation. The sandbox then raises `PermissionError` for filesystem calls
and `RuntimeError` for other calls. A future that fails with
`OsCallNotHandledException` raises `TypeError`. Compose handlers before
passing one OS callback.

A feed on a finished session raises `StateError`. For the `cwd`
parameter of `feedRun` or `feedStart`, an unpaired surrogate raises Dart
`ArgumentError`, and a relative path or a string containing a NUL byte raises
`MontyRuntimeError` with Python `ValueError`. Conversion failure while binding
a value supplied through `externalLookup` finishes the session and propagates
the conversion error to Dart. Python conversion refusals use
`MontyRuntimeError`, while values outside Python's representable types can
raise `ArgumentError`. See [pass values](../user/values.md) for conversion
rules and [host functions](../tutorials/host-functions-intro.md) for
`externalLookup`.
