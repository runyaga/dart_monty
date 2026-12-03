# Run Python from Dart

This walkthrough runs Python from a Dart command-line application. It creates
a pool, keeps state across feeds, exposes a Dart function, supplies an
in-memory file, and handles a Python error.

## Install

Use Dart `^3.10.0` on a supported native desktop or server target. The build
hook installs a verified worker when the bundled manifest lists the target.
For other targets, provision a [native worker](../native-worker.md) and pass
its path as `Monty.withPool(workerLocation: ...)`.

```sh
dart create -t console monty_start
cd monty_start
dart pub add dart_monty
```

The `package:dart_monty/dart_monty.dart` library supplies the host function
and filesystem APIs below. See [installation](install.md) for browser and
Flutter setup.

Each Dart block replaces `bin/main.dart`. Run it with:

```sh
dart run bin/main.dart
```

## Run an expression

Follows [`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/01_one_shot.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun('2 ** 10');
    print(result);
    print(result.dartValue);
  }),
);
```

Output:

```text
MontyInt(1024)
1024
```

`withPool` and `withSession` await their callbacks, pass the callback result
to the caller, and close the pool and session afterward.

### How results print

`feedRun` returns the last expression as a `MontyValue`. Printing it shows
the wrapper type, such as `MontyInt(1024)`, and a feed without a final
expression such as `x = 1` returns `MontyNone()`. `.dartValue` unwraps the
value to a Dart value, so `MontyInt(1024)` becomes `1024`, and tuples and lists
become Dart lists. The [conversion and printing table](values.md#conversion-and-printing-table)
lists every wrapper.

### Defaults used in these examples

The examples here use the native desktop and server defaults. The backend is
`MontyBackend.platformDefault`, which is the process backend on those targets.
The pool starts one worker and grows on demand up to the processor count of
the machine (`minProcesses: 1`, `maxProcesses` unset). `checkoutTimeout` and
`requestTimeout` are unset. Session limits are `const ResourceLimits()`, which
sets the maximum recursion depth and suspension count to `1000` each. See
[execution settings](api-reference.md) to change them.

## Keep state across feeds

Follows [`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/02_stateful.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    await session.feedRun(
      'counter = initial',
      inputs: const {'initial': MontyInt(40)},
    );
    await session.feedRun('counter += 2');
    final result = await session.feedRun('counter');
    print(result);
    print(result.dartValue);
  }),
);
```

Output:

```text
MontyInt(42)
42
```

Inputs bind Python globals. Later feeds in the same session retain both the
input bindings and globals that Python code creates, such as `counter`. A
checkout obtains a session from the pool, and each `pool.withSession` call
uses a separate checkout with an independent namespace. See [values](values.md)
for conversion and [restoration](suspend-and-restore.md) for saved state.

## Call a Dart function

Follows [`03_externals_and_os.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/03_externals_and_os.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun(
      'double_value(21)',
      externalLookup: {
        'double_value': MontyHostFunction('double_value', (args, kwargs) {
          if (args case [MontyInt(:final value)] when kwargs.isEmpty) {
            return MontyInt(value * 2);
          }
          throw const ExternalException(
            'TypeError',
            'double_value expects one integer',
          );
        }),
      },
    );
    print(result);
    print(result.dartValue);
  }),
);
```

Output:

```text
MontyInt(42)
42
```

The `externalLookup` key exposes `double_value` to Python for this feed, and
`MontyHostFunction('double_value', ...)` builds the named Dart function. Here
the callback receives `args` as `[MontyInt(21)]` and an empty `kwargs` map, and
the returned `MontyInt(42)` becomes the result of the Python call.

The callback receives positional arguments and keyword arguments. Validate
both before using them. Supply `externalLookup` for each feed that calls the
function.

### Host function errors

`ExternalException('TypeError', 'double_value expects one integer')` raises a
Python `TypeError` in the calling feed, and `str()` of that exception is the
message. A Python `try` block can catch it by type. See [host functions](../tutorials/host-functions-intro.md) for
lookup ownership and asynchronous callbacks. The
[`ExternalException` contract](../deep-dives/error-hierarchy.md#separate-host-failures-from-python-failures)
covers unknown types, null messages and other Dart throws.

## Supply an in-memory file

Follows [`14_file_io.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/14_file_io.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final os = OSAccess(
      files: [MemoryFile('/data/message.txt', 'hello from Dart')],
    );
    final result = await session.feedRun(
      "with open('/data/message.txt') as file:\n"
      '    message = file.read()\n'
      'message',
      os: os.call,
    );
    print(result);
    print(result.dartValue);
  }),
);
```

Output:

```text
MontyString(hello from Dart)
hello from Dart
```

`open` is a Python builtin whose file operations are routed through the OS
handler supplied as `os: os.call`. Here, `file.read()` reads the text from the
`MemoryFile` in the in-memory namespace of `OSAccess`, and the host filesystem
is not exposed. Pass the OS handler explicitly to each feed that needs file
access. See [OS access](../reference/os-access.md)
for file operations and [directory mounts](../reference/host-directory-mounts.md)
for host files and directory sources.

## Handle a Python error and combine the steps

This combines the preceding steps and adds error handling following [`08_all_errors.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/08_all_errors.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final os = OSAccess(
      files: [MemoryFile('/data/message.txt', 'hello from Dart')],
    );
    final functions = {
      'double_value': MontyHostFunction('double_value', (args, kwargs) {
        if (args case [MontyInt(:final value)] when kwargs.isEmpty) {
          return MontyInt(value * 2);
        }
        throw const ExternalException(
          'TypeError',
          'double_value expects one integer',
        );
      }),
    };

    await session.feedRun(
      'counter = initial',
      inputs: const {'initial': MontyInt(20)},
    );
    await session.feedRun('counter += 1');
    final doubled = await session.feedRun(
      'double_value(counter)',
      externalLookup: functions,
    );
    print(doubled.dartValue);

    final message = await session.feedRun(
      "with open('/data/message.txt') as file:\n"
      '    message = file.read()\n'
      'message',
      os: os.call,
    );
    print(message.dartValue);

    try {
      await session.feedRun('1 / 0');
    } on MontyRuntimeError catch (error) {
      if (error.exception.excType != 'ZeroDivisionError') {
        rethrow;
      }
      print(error.exception.excType);
    }

    final counter = await session.feedRun('counter');
    print(counter.dartValue);
  }),
);
```

Output:

```text
42
hello from Dart
ZeroDivisionError
21
```

Here, `1 / 0` becomes a Dart `MontyRuntimeError` that `on MontyRuntimeError`
catches, with `exception.excType == 'ZeroDivisionError'`. This ordinary Python error
leaves the session usable, and the earlier `counter` is still `21`. Worker allocator
failure also raises `MontyRuntimeError`, but ends the session. See
[execution failures](../deep-dives/error-hierarchy.md) for recovery rules.

The [combined example](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/example.dart) also demonstrates
result chaining. Continue with [execution settings](api-reference.md),
[host functions](../tutorials/host-functions-intro.md),
[files](../reference/os-access.md), and [suspension and restoration](suspend-and-restore.md).
The [quick tour](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/example.dart)
on the pub.dev example page covers expressions, persistent state, inputs, host
functions and error recovery without file I/O.
