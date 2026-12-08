# Read and write memory files

`OSAccess` supplies an in-memory filesystem and environment values to Python.
Pass its `call` method through the `os` named parameter on each feed. Memory files do
not expose the host filesystem. Use [directory mounts](#host-directory-mounts)
for native directories or bounded in-memory directory sources
([`lib/src/core/mount/mount_dir.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_dir.dart)).

A new `OSAccess` holds the supplied files, their parent directories and `/`.
With no files it holds only `/`. Its environment holds the supplied entries and
defaults to an empty map. Paths and environment keys that are not listed are
not inherited from the host
([`lib/src/core/mount/os_access.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access.dart),
[`lib/src/core/mount/os_access_tree.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access_tree.dart)).

`OSAccess.files` and `OSAccess.environ` default to empty collections. Omit either
argument or pass an empty collection. Explicit `null` is not accepted. The
constructor copies `files`, retains a nonempty `environ` map, and copies an
empty `environ` map.

## Read, write and append

This combines `open()` from [14_file_io.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/14_file_io.dart) with environment reads like [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/03_externals_and_os.dart).

`Monty.withPool` supplies the pool and `pool.withSession` supplies the session
that runs each feed. See [getting started](../getting-started/dart.md) for
setup and [Execution API](../api/pools.md) for backend, policy and
resource limits. `feedRun` returns the final expression as a `MontyValue`, and
a feed that ends with a statement returns `MontyNone()`. `.dartValue` unwraps a
value, so Python strings become strings and lists and tuples become lists
([`lib/src/core/monty_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart),
[`lib/src/protocol/values/monty_value.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/values/monty_value.dart)). See
[how results print](../concepts/values.md#conversion-and-printing-table).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    final file = MemoryFile('/data/message.txt', const TextFileContent('seed'));
    final os = OSAccess(files: [file], environ: {'APP_ENV': 'test'});
    final result = await session.feedRun(
      '''
import os
with open('/data/message.txt', 'w') as file:
    file.write('hello')
with open('/data/message.txt', 'a') as file:
    file.write(' world')
with open('/data/message.txt') as file:
    text = file.read()
[text, os.getenv('APP_ENV')]
''',
      os: os.call,
    );
    print(result.dartValue);
    print(switch (file.content) {
      TextFileContent(:final value) => value,
      BytesFileContent(:final value) => value,
    });
    final missing = await session.feedRun(
      '''
try:
    open('/missing.txt').read()
except FileNotFoundError:
    message = 'missing file'
message
''',
      os: os.call,
    );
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
inspect the same object after the feed. File operations accept and return
`FileContent`. Text content uses `TextFileContent` and binary content uses
`BytesFileContent`. Their `value` fields hold the string or byte
buffer. Byte content retains the supplied buffer without copying it. `OSAccess.files` includes files created during
execution. It excludes files removed by `unlink` and files replaced by an
overwriting rename. Reuse the `OSAccess` instance to retain state across feeds
([`lib/src/core/mount/os_access_files.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access_files.dart),
[`lib/src/core/mount/os_access_directories.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access_directories.dart),
[`lib/src/core/mount/file_content.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/file_content.dart)).

Python globals persist across feeds in the same session. Filesystem state
belongs to the `OSAccess` instance passed to each feed
([`lib/src/core/monty_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart),
[`lib/src/core/mount/os_access.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access.dart)).

`OSAccess` raises Python filesystem exceptions such as `FileNotFoundError` and
`IsADirectoryError`. It does not enforce `MemoryFile.permissions` and does not
raise `PermissionError`. A declined filesystem call, a read-only `MountDir` or
a custom handler can produce `PermissionError`. Python can catch these
exceptions as above. An uncaught failure reaches Dart as `MontyRuntimeError`,
and `exception.excType` names the Python exception type
([`lib/src/core/mount/os_access.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access.dart),
[`lib/src/core/host_answers.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/host_answers.dart),
[`lib/src/protocol/monty_error.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/monty_error.dart)). See the
[error hierarchy](../api/errors.md#externalexception).

## Compose an OS handler

Try it live: [multi-file script runner](https://runyaga.github.io/dart_monty/demos/index.html).

This extends the custom handler in
[03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/03_externals_and_os.dart)
by intercepting an environment lookup and delegating other calls to
`OSAccess.call`.

An `OsHandler` receives a call name, positional `MontyValue` arguments and
keyword arguments. For the `os.getenv` calls below, the name is `'os.getenv'`,
`args[0]` is a `MontyString` key and `args[1]` is the default, or `MontyNone()`
when omitted. `MontyString` compares by its string value. `ExternalException(PythonException.permissionError, message)` raises that Python exception, and here
`str(error)` is the supplied message `SECRET is private`
([`lib/src/core/host_answers.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/host_answers.dart),
[`lib/src/protocol/values/monty_value_scalars.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/values/monty_value_scalars.dart)). See the
[error hierarchy](../api/errors.md#externalexception).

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
          throw const ExternalException(
            PythonException.permissionError,
            'SECRET is private',
          );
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
decline, and return futures only for accepted calls
([`lib/src/core/host_answers.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/host_answers.dart)).

For `os.getenv`, an absent key must return `args[1]`, including `MontyNone()`
when the call omits the default. The worker does not apply the default afterward.
Other Dart throws follow the [host exception text rule](../concepts/security.md#host-exception-text).

## Open files and routing

Python `open` returns a `MontyFileHandle` from the host handler. It carries a
virtual `path`, a canonical `mode` and a `position`, rather than a live host OS
handle. With the mode omitted, `open` returns mode `'r'` and position
`BigInt.zero`
([`lib/src/protocol/values/monty_value_structured.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/values/monty_value_structured.dart),
[`lib/src/core/mount/os_access_files.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access_files.dart)).

Opening in `'w'` mode truncates immediately. File reads and writes reach the
handler as `Path.read_text`, `Path.read_bytes`, `Path.append_text` or
`Path.append_bytes`, with a normalized `MontyPath` as `args[0]`. Direct Dart
calls to `OSAccess.call` also accept a `MontyFileHandle` as the first argument
of read, write and append calls, and route by its virtual path. `close()` and
leaving a `with` block update interpreter file state without an OS callback, so
a returned `MontyFileHandle` needs no closing from Dart
([`lib/src/protocol/values/monty_value_structured.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/values/monty_value_structured.dart),
[`lib/src/core/mount/os_access.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access.dart),
[`lib/src/core/mount/os_access_files.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access_files.dart)).

Host-module imports, stub requests and `typing.get_type_hints` lookups use the
session module map before file imports, mounts or the handler. See
[Filesystem access](../concepts/filesystem.md#import-routing) for routing and
[host type hints](../api/host-modules.md#host-type-hints) for target-specific results.
`feedRun` waits for system sleeps within the session sleep budget.
`FunctionSnapshot.resumeAuto`, called on a snapshot from [`feedStart`](../api/suspend-and-resume.md), routes those sleeps to mounts and the OS handler.
Session `OsPolicy` can supply deterministic clock, time-zone, sleep and random
behavior before callbacks
([`lib/src/core/monty_session.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart),
[`lib/src/protocol/monty_snapshot.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/monty_snapshot.dart),
[`lib/src/core/host_answers.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/host_answers.dart)). See [Host modules](../api/host-modules.md) and
[Execution API](../api/pools.md).

## Filesystem ownership

Each feed receives its mounts and OS callback explicitly. Mounts answer paths
inside their virtual namespaces before the fallback handler. Native host
access requires an explicit `MountDir` capability. `DirectorySource` and
`MountDir.fromSource` serve memory trees on process, FFI and browser transports
([`lib/src/core/mount/mount_dir.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_dir.dart),
[`lib/src/transport/mount/mount_transport_admission.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/mount_transport_admission.dart)).

`OSAccess` owns one memory namespace without mount boundaries. Its constructor
parameter `maxTotalFileBytes` defaults to the exported constant
`maxTotalFileBytesDefault` (50,000,000 bytes). Text counts as UTF-8 bytes, and
binary content counts by byte length. Null removes the cap. A negative value
raises `ArgumentError`
([`lib/src/core/mount/os_access.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access.dart),
[`lib/src/core/mount/os_access_files.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access_files.dart)).

Seeded `MemoryFile` content counts toward the total, even when it exceeds the
cap at construction. `OSAccess` checks the cap only when a write or append
increases a file's byte size. It raises `OSError` with
`[Errno 28] No space left on device: <repr of path>` for growth beyond the cap.
It allows same-size or smaller writes above the cap. `CallbackFile` content
is exempt
([`lib/src/core/mount/os_access_files.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access_files.dart)).
`unlink` and a rename that overwrites a destination release the removed file's
bytes from the total (`lib/src/core/mount/os_access_files.dart:53`,
`lib/src/core/mount/os_access_directories.dart:49`,
`lib/src/core/mount/os_access_files.dart:218-222`).

The application owns storage lifetime, cross-session quotas and transfer
policy. Core enforces per-feed mount budgets and overlay lifetime
([`lib/src/transport/mount/source_mount_table.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/source_mount_table.dart)). See
[Directory mounts](#host-directory-mounts) and [Filesystem access](../concepts/filesystem.md).

## Host-backed virtual files

`package:dart_monty/unsafe_callback_file.dart` exports `CallbackFile` for
application-backed file contents. Its callbacks run host code with host
permissions. Review the [security contract](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/unsafe_callback_file.dart)
before exposing that capability.

Custom OS handlers, `CallbackFile` callbacks and custom `AbstractFile`
implementations follow the [host exception text rule](../concepts/security.md#host-exception-text).

## Host directory mounts

`MountDir` maps an opened native host directory to a virtual path. Import
`package:dart_monty/dart_monty.dart` to use it and `OSAccess`
([exports](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/dart_monty.dart)).
[`DirectorySource`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/directory_source.dart) holds a
directory tree in memory, and `MountDir.fromSource` maps that tree to a
virtual path on process, FFI, `ffiWasm` and browser transports. See
[In-memory directory sources](#in-memory-directory-sources)
([transport admission](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/mount_transport_admission.dart)).

### Construction and lifetime

[`MountDir`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_dir.dart) defines construction,
capability ownership, access modes, budgets, close behavior, and finalization.
`MountDir(hostPath: ..., virtualPath: ...)` opens a native directory.
`MountDir.fromSource(source: ..., virtualPath: ...)` borrows a source.
Both constructors default to `MountMode.overlay`, unlimited writes
(`writeBytesLimit: null`) and `memoryUsageLimit: 100000000` bytes.
A negative budget raises `RangeError`, and a virtual path that is not absolute
raises `ArgumentError`.

[`MountMode`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_mode.dart)
provides `readOnly`, `overlay` and `readWrite`. See
[Modes and lifetime](../concepts/filesystem.md#modes-and-lifetime) for mutation
rules and budget errors.

`mount.close()` prevents later feeds and leaves a borrowed source open.
An admitted feed retains its capability until completion or disposal.
Close mounts and sources after interpreter work ends
([mount lifetime](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_dir.dart),
[source leases](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/source_mount_table.dart)).
Pass mounts as a list through `mount:` and an OS callback through `os:` on
each feed. Mount paths route before the fallback callback
([feed API](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart)).
See [Filesystem access](../concepts/filesystem.md#routing-snapshots-and-cwd)
for working-directory and snapshot rules.

### In-memory directory sources

[`DirectorySource`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/directory_source.dart) holds a
directory tree in memory. It is exported by
`package:dart_monty/dart_monty.dart`.

This follows [19_browser_directory_source.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/19_browser_directory_source.dart)
and [13_browser_mounts.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/13_browser_mounts.dart).
The read-write mount retains Python writes in the source. After the awaited
write feed completes, later feeds and `source.tree()` see the written bytes.
For an in-memory source, persistence means retention in that source and never
a save to host disk
([source writes](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/source_mount_writes.dart)).

```dart
import 'dart:convert';

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  final source = DirectorySource.memory(
    files: {'notes/readme.txt': utf8.encode('read me')},
    directories: {'scratch'},
  );
  try {
    final mount = MountDir.fromSource(
      source: source,
      virtualPath: '/data',
      mode: MountMode.readWrite,
    );
    try {
      await Monty.withPool(
        (pool) => pool.withSession((session) async {
          final result = await session.feedRun(
            '''
from pathlib import Path
Path('/data/scratch/answer.txt').write_text('kept')
Path('/data/notes/readme.txt').read_text()
''',
            mount: [mount],
          );
          print(result.dartValue);
        }),
      );
      final tree = source.tree();
      if (tree.files['scratch/answer.txt'] case final bytes?) {
        print(utf8.decode(bytes));
      } else {
        throw StateError('missing scratch/answer.txt');
      }
    } finally {
      mount.close();
    }
  } finally {
    source.close();
  }
}
```

Output:

```text
read me
kept
```

The text operations of a source mount read and write UTF-8 bytes
([reads](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/source_mount_reads.dart),
[writes](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/source_mount_writes.dart)).

`DirectorySource.memory` takes the seed files, the seed directories and the
storage limit (`storageBytesLimit`). The seed collections default to empty, and the storage limit
defaults to 100000000 bytes
([source constructor](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/directory_source.dart)).

A seed path is relative to the root directory and may hold Unicode. The
empty string `''` names the root, so `directories` accepts it and `files`
rejects it. An absolute path, a path with an empty, a `.` or a `..`
component, with a NUL, with a trailing slash or with an unpaired surrogate,
a path named as both file and directory, and an entry placed under a file
raise `ArgumentError`. A negative limit, a limit above 2^53, a file byte
outside 0..255 and a seed above the limit raise `RangeError`. The `RangeError` for a seed above
the limit names the limit and the charge reached when the bound refuses the
seed. That charge is at least the limit plus one and at most the full total
([seed validation](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_seed.dart),
[storage limits](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_storage.dart)).

The limit bounds the retained contents of the source
([storage charges](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_storage.dart)):

```text
Each non-root entry:
  256 + UTF-8 byte length of its canonical relative path

Each file:
  its entry charge + its byte length

Root directory:
  0
```

An implicit parent directory counts once, and an empty directory counts. The
storage bound is checked before the source copies anything
([seed charges](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_seed.dart)).

Construction copies the caller's collections and bytes. A tree copies the
bytes again and publishes unmodifiable collections, so a later change to the
caller's map or buffer cannot reach the tree
([seed copies](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_seed.dart),
[tree copies](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/mount/directory_tree.dart)). A
[`DirectoryTree`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/mount/directory_tree.dart)
maps each file path to its bytes and lists the directory paths. Tree paths are
canonical root-relative paths, the root directory is `''`, and every parent
directory appears in the tree
([tree snapshot](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_lease.dart)).

`DirectorySource.tree()` acquires the directory while it copies the files and
releases it before returning. `close()` prevents later tree calls, and a tree
returned before close remains usable. Repeated calls to `close()` succeed. A
tree call after `close()` raises `StateError`. The source has no finalizer: an
explicit close stops later use, and the garbage collector reclaims a source
that no caller holds
([source lifetime](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/directory_source.dart),
[capability lifetime](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_capability.dart)).

### Platforms and discovery

The class and session signatures compile on every backend.
[`MountDir`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_dir.dart) defines native-only
construction behavior. [`OSAccess`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/os_access.dart) remains
available on browser backends.

Native `MountDir(...)` needs the mount library from the `build_worker: true`
build-hook code asset, or one beside the package worker in
`lib/src/bin/<os>-<arch>/`. The constructor throws
`NativeMountUnavailableException` when
that library is missing, and Example 12 catches it and prints `skipping: ...`.
See [Deployment](../reference/deployment.md). `MountDir.fromSource(...)` has no
native requirement
([native discovery](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/native_mount_service_ffi.dart),
[source construction](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_dir.dart)).

Sandbox filesystem exceptions retain upstream types and messages. Mixed-list
refusal and the list-only `mount:` parameter are deliberate differences from
upstream's binding. Native host-directory budgets belong to `monty-fs`.
The Dart source-mount table enforces source-mount write and memory budgets,
and `DirectorySource.memory` separately bounds retained source storage
([admission](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/mount_transport_admission.dart),
[mount tables](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/source_mount_table.dart),
[source storage](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/mount/memory_directory_storage.dart)).

See [execution model](../concepts/security.md) for synchronous host-call behavior
and the separation of mount budgets from worker interpreter memory limits.
