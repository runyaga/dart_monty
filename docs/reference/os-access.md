# Read and write memory files

`OSAccess` supplies an in-memory filesystem and environment values to Python.
Pass its `call` method through the `os` named parameter on each feed. Memory files do
not expose the host filesystem. Use [directory mounts](host-directory-mounts.md)
for native directories or bounded in-memory directory sources.

## Read, write and append

This follows [14_file_io.dart](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/14_file_io.dart) and the OS
handler setup in [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/03_externals_and_os.dart).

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
content. `OSAccess.files` includes files created during execution.
Reuse the `OSAccess` instance to retain state across feeds.

Filesystem failures use Python types such as FileNotFoundError,
IsADirectoryError and PermissionError. Python can catch them as above.
An uncaught failure reaches Dart as `MontyRuntimeError`.

## Compose an OS handler

This follows the custom handler in
[03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/example/core/03_externals_and_os.dart).
An `OsHandler` receives a name, positional arguments and keyword arguments.
Handle selected operations and delegate the rest to `OSAccess.call`.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final os = OSAccess(environ: {'APP_ENV': 'test'});
    final OsHandler handler = (name, args, kwargs) {
      if (name == 'os.getenv' && args.first == const MontyString('SECRET')) {
        throw const ExternalException('PermissionError', 'SECRET is private');
      }
      return os.call(name, args, kwargs);
    };
    final result = await session.feedRun('''
import os
try:
    os.getenv('SECRET')
except PermissionError as error:
    message = str(error)
[os.getenv('APP_ENV'), os.getenv('ABSENT', 'fallback'), message]
''', os: handler);
    print(result.dartValue);
  }),
);
```

Output: `[test, fallback, SECRET is private]`.

A handler declines an unsupported call by throwing `OsCallNotHandledException`
synchronously. The interpreter then raises `PermissionError` for filesystem
calls and `RuntimeError` for other calls. The same exception delivered through
a failed future raises `TypeError`. Keep a handler synchronous when it can
decline, and return futures only for accepted calls.

For `os.getenv`, an absent key must return the second positional argument.
The worker does not apply the default afterward. `ExternalException` chooses
a Python exception. Other Dart throws become Python `Exception`.

## Open files and routing

Python `open` returns a `MontyFileHandle` from the host handler. This value
contains a virtual path and mode, rather than a live host OS handle. Read,
write and append calls accept it as their first argument. Other path operations
receive paths. `OSAccess` routes handle operations by virtual path.

Host-module imports and stub requests use the session module map before mounts
or the handler. `feedRun` waits for system sleeps within the session sleep
budget. Manual `resumeAuto` routes those sleeps to mounts and the OS handler.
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
permissions. Review the [security contract](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/lib/src/core/mount/callback_file.dart)
before exposing that capability.
