# Read and write memory files

`OSAccess` supplies an in-memory filesystem and environment values to Python.
Pass its `call` method through the `os` named parameter on each feed. Memory files do
not expose the host filesystem. Use [directory mounts](host-directory-mounts.md)
for native directories or bounded in-memory directory sources.

A new `OSAccess` holds the supplied files, their parent directories and `/`.
With no files it holds only `/`. Its environment holds the supplied entries and
defaults to an empty map. Paths and environment keys that are not listed are
not inherited from the host.

## Read, write and append

This combines `open()` from [14_file_io.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/14_file_io.dart) with environment reads like [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/03_externals_and_os.dart).

`Monty.withPool` supplies the pool and `pool.withSession` supplies the session
that runs each feed. See [getting started](../user/getting-started.md) for
setup and [Execution API](../user/api-reference.md) for backend, policy and
resource limits. `feedRun` returns the final expression as a `MontyValue`, and
a feed that ends with a statement returns `MontyNone()`. `.dartValue` unwraps a
value, so Python strings become strings and lists and tuples become lists. See
[how results print](../user/getting-started.md#how-results-print).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final file = MemoryFile('/data/message.txt', 'seed');
    final os = OSAccess(files: [file], environ: {'APP_ENV': 'test'});
    final result = await session.feedRun('''
import os
with open('/data/message.txt', 'w') as file:
    file.write('hello')
with open('/data/message.txt', 'a') as file:
    file.write(' world')
with open('/data/message.txt') as file:
    text = file.read()
[text, os.getenv('APP_ENV')]
''', os: os.call);
    print(result.dartValue);
    print(file.content);
    final missing = await session.feedRun('''
try:
    open('/missing.txt').read()
except FileNotFoundError:
    message = 'missing file'
message
''', os: os.call);
    print(missing.dartValue);
  }),
);
```

Output:

```text
[hello world, test]
hello world
missing file
```

A seeded file creates its parent directories. A new file requires an existing
parent. Python's pathlib `mkdir` method creates missing parents with `parents=True`.
Write mode truncates a file or creates one. Append mode retains existing
content. Writes update the supplied `MemoryFile.content` in place, so Dart can
inspect the same object after the feed. Text content is a `String` and binary
content is a `Uint8List`. `OSAccess.files` includes files created during
execution. Reuse the `OSAccess` instance to retain state across feeds.

Python globals persist across feeds in the same session. Filesystem state
belongs to the `OSAccess` instance passed to each feed.

`OSAccess` raises Python filesystem exceptions such as `FileNotFoundError` and
`IsADirectoryError`. It does not enforce `MemoryFile.permissions` and does not
raise `PermissionError`. A declined filesystem call, a read-only `MountDir` or
a custom handler can produce `PermissionError`. Python can catch these
exceptions as above. An uncaught failure reaches Dart as `MontyRuntimeError`,
and `exception.excType` names the Python exception type. See the
[error hierarchy](../deep-dives/error-hierarchy.md#separate-host-failures-from-python-failures).

## Compose an OS handler

Try it live: [multi-file script runner](https://runyaga.github.io/dart_monty/demos/index.html).

This extends the custom handler in
[03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/03_externals_and_os.dart)
by intercepting an environment lookup and delegating other calls to
`OSAccess.call`.

An `OsHandler` receives a call name, positional `MontyValue` arguments and
keyword arguments. For the `os.getenv` calls below, the name is `'os.getenv'`,
`args[0]` is a `MontyString` key and `args[1]` is the default, or `MontyNone()`
when omitted. `MontyString` compares by its string value. Throwing
`ExternalException(type, message)` raises that Python exception, and here
`str(error)` is the supplied message `SECRET is private`. See the
[error hierarchy](../deep-dives/error-hierarchy.md#separate-host-failures-from-python-failures).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final os = OSAccess(environ: {'APP_ENV': 'test'});
    final result = await session.feedRun(
      '''
import os
try:
    os.getenv('SECRET')
except PermissionError as error:
    message = str(error)
[os.getenv('APP_ENV'), os.getenv('ABSENT', 'fallback'), message]
''',
      os: (name, args, kwargs) {
        if ((name, args) case (
          'os.getenv',
          [MontyString(value: 'SECRET'), ...],
        )) {
          throw const ExternalException('PermissionError', 'SECRET is private');
        }
        return os.call(name, args, kwargs);
      },
    );
    print(result.dartValue);
  }),
);
```

Output:

```text
[test, fallback, SECRET is private]
```

A handler declines an unsupported call by throwing `OsCallNotHandledException`
synchronously. The interpreter then raises `PermissionError` for filesystem
calls and `RuntimeError` for other calls. The same exception delivered through
a failed future raises `TypeError`. Keep a handler synchronous when it can
decline, and return futures only for accepted calls.

For `os.getenv`, an absent key must return `args[1]`, including `MontyNone()`
when no default was supplied. The worker does not apply the default afterward.
Other Dart throws become Python `Exception`.

## Open files and routing

Python `open` returns a `MontyFileHandle` from the host handler. It carries a
virtual `path`, a canonical `mode` and a `position`, rather than a live host OS
handle. With the mode omitted, `open` returns mode `'r'` and position
`BigInt.zero`.

Opening in `'w'` mode truncates immediately. File reads and writes reach the
handler as `Path.read_text`, `Path.read_bytes`, `Path.append_text` or
`Path.append_bytes`, with a normalized `MontyPath` as `args[0]`. Direct Dart
calls to `OSAccess.call` also accept a `MontyFileHandle` as the first argument
of read, write and append calls, and route by its virtual path. `close()` and
leaving a `with` block update interpreter file state without an OS callback, so
a returned `MontyFileHandle` needs no closing from Dart.

Host-module imports and stub requests use the session module map before mounts
or the handler. `feedRun` waits for system sleeps within the session sleep
budget. `FunctionSnapshot.resumeAuto`, called on a snapshot from [`feedStart`](../user/suspend-and-restore.md), routes those sleeps to mounts and the OS handler.
Session `OsPolicy` can supply deterministic clock, time-zone, sleep and random
behavior before callbacks. See [Host modules](host-modules.md) and
[Execution API](../user/api-reference.md).

## Filesystem ownership

Each feed receives its mounts and OS callback explicitly. Mounts answer paths
inside their virtual namespaces before the fallback handler. Native host
access requires an explicit `MountDir` capability. `DirectorySource` and
`MountDir.fromSource` serve memory trees on process, FFI and browser transports.

`OSAccess` owns one memory namespace without mount boundaries or filesystem
budgets. The application owns storage lifetime, cumulative quotas and transfer
policy. Core enforces per-feed mount budgets and overlay lifetime. See
[Directory mounts](host-directory-mounts.md).

## Host-backed virtual files

`package:dart_monty/unsafe_callback_file.dart` exports `CallbackFile` for
application-backed file contents. Its callbacks run host code with host
permissions. Review the [security contract](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/unsafe_callback_file.dart)
before exposing that capability.
