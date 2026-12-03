# Handle execution failures

Interpreter and worker failures throw typed `MontyError` values. Inspect the
subtype before deciding whether to reuse a session. A `MontyError` catch does
not cover Dart argument, state, or conversion errors.

| Failure | Diagnostic fields | Session outcome and action |
|---|---|---|
| `MontySyntaxError` | `exception`, `traceback`, `display()` | Usable. Correct the source |
| Ordinary `MontyRuntimeError` | `exception`, `traceback`, `display()` | Usable. Handle the Python exception |
| Interpreter resource limit | `MontyRuntimeError` with `exception` identifies `MemoryError`, `TimeoutError`, `RecursionError`, or budget failure | Usable. Reduce work or choose appropriate limits for a new checkout |
| Worker allocator termination | `MontyRuntimeError`, `MemoryError`, termination message, empty traceback | Finished. Close it and acquire a replacement |
| `MontyTypingError` | `exception`, `display()` | Usable. The rejected feed does not run |
| `MontyCrashedError` | `exception`, `timedOut`, `exitStatus` | Finished. Close it and acquire a replacement |
| `ReentrantPoolExhaustedError` | Dart error message | Unchanged. A host callback checked out from its own full pool. Use a pool with spare workers or check out outside the callback |
| `StateError`, `ArgumentError` | Dart error message | Correct API use. These types alone do not establish session health |

## Catch and format Python errors

Follows [`08_all_errors.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/08_all_errors.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    try {
      await session.feedRun('1 / 0');
    } on MontyError catch (error) {
      if (error is! MontyRuntimeError) rethrow;
      if (error.exception.excType != 'ZeroDivisionError') rethrow;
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

`exception.excType` and `exception.message` carry the Python type and text.
Syntax and runtime errors accept `display('traceback')`, `display('type-msg')`,
and `display('msg')`. The default includes the traceback. `Frame` entries are
outermost first, with one-based line and column positions, `filename`,
`functionName`, and `sourceLine`. `MontyTypingError.display()` returns its
rendered diagnostics and takes no format argument.

## Distinguish limits from worker death

Follows [`09_session_settings.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/09_session_settings.dart).

An interpreter memory limit raises Python `MemoryError` with a traceback and
leaves the session usable. Worker allocator termination exits with code 65,
raises `MontyRuntimeError` with `MemoryError`, and finishes the session. Its
message is `the worker exceeded its memory limit and was terminated`, with
no traceback. An empty traceback alone does not identify worker termination.
Host conversion errors and print collector overflow can also lack one.

A request timeout, duration backstop, dead worker, or protocol violation raises
`MontyCrashedError` and finishes the session. `timedOut` identifies a deadline
kill. `exitStatus` contains an OS exit status when available and is null for
deadline kills, signal deaths, and browser workers. Core performs no
application replay. See the [execution model](../reference/execution-model.md)
for transport isolation and cooperative FFI limits.

## Separate host failures from Python failures

Follows [`03_externals_and_os.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/03_externals_and_os.dart).

A host callback can throw `ExternalException` to select a known Python
exception. Other Dart throws become Python `Exception`. Python can catch the
converted exception. If it escapes, the feed raises a `MontyError` in Dart.
Manual snapshot answers validate exception types before resuming. See
[suspension handling](../user/suspend-and-restore.md).

An OS callback can throw `OsCallNotHandledException` synchronously to decline
an operation. The sandbox then raises `PermissionError` for filesystem calls
and `RuntimeError` for other calls. A future that fails with
`OsCallNotHandledException` raises `TypeError`. Compose handlers before
passing one OS callback.

A feed on a finished session raises `StateError`. An invalid working-directory
string, such as an unpaired surrogate, raises `ArgumentError`. Lookup-value
conversion failure finishes the session and propagates the conversion error
to Dart. Python conversion refusals use `MontyRuntimeError`, while values
outside Python's representable types can raise `ArgumentError`.
