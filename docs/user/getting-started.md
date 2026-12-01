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

Follows [`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/01_one_shot.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final result = await session.feedRun('2 ** 10');
    print(result.dartValue);
  }),
);
```

Output: `1024`.

`withPool` closes the pool after its callback, and `withSession` closes the
session. `feedRun` returns the last expression as a `MontyValue`. A feed
without a final expression returns `MontyNone`. `dartValue` exposes the Dart
representation.

## Keep state across feeds

Follows [`02_stateful.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/02_stateful.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    await session.feedRun(
      'counter = initial',
      inputs: {'initial': const MontyInt(40)},
    );
    await session.feedRun('counter += 2');
    final result = await session.feedRun('counter');
    print(result.dartValue);
  }),
);
```

Output: `42`.

Inputs bind Python globals. Later feeds in the same session retain them.
A separate checkout has an independent namespace. See [values](values.md)
for conversion and [restoration](suspend-and-restore.md) for saved state.

## Call a Dart function

Follows [`03_externals_and_os.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/03_externals_and_os.dart).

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
    print(result.dartValue);
  }),
);
```

Output: `42`.

The callback receives positional arguments and keyword arguments. Validate
both before using them. `ExternalException` selects a Python exception for
invalid arguments. Supply `externalLookup` for each feed that calls the
function. See [host functions](../tutorials/host-functions-intro.md) for
lookup ownership and asynchronous callbacks.

## Supply an in-memory file

Follows [`14_file_io.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/14_file_io.dart).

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
    print(result.dartValue);
  }),
);
```

Output: `hello from Dart`.

This file belongs to an in-memory namespace. It exposes no host filesystem.
Pass the OS handler explicitly to each feed. See [OS access](../reference/os-access.md)
for file operations and [directory mounts](../reference/host-directory-mounts.md)
for host files and directory sources.

## Handle a Python error

Follows [`08_all_errors.dart`](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/08_all_errors.dart).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final os = OSAccess(
      files: [MemoryFile('/data/message.txt', 'hello from Dart')],
    );
    final functions = <String, MontyValue>{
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
      inputs: {'initial': const MontyInt(20)},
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
    } on MontyError catch (error) {
      if (error is! MontyRuntimeError) rethrow;
      if (error.exception.excType != 'ZeroDivisionError') rethrow;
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

This ordinary Python error leaves the session usable. Worker allocator
failure also raises `MontyRuntimeError`, but ends the session. See
[execution failures](../deep-dives/error-hierarchy.md) for recovery rules.

The [combined example](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/example.dart) also demonstrates
result chaining. Continue with [execution settings](api-reference.md),
[host functions](../tutorials/host-functions-intro.md),
[files](../reference/os-access.md), and [suspension and restoration](suspend-and-restore.md).
