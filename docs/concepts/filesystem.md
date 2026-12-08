# Filesystem access

Python filesystem calls can reach an in-memory OS namespace, explicit directory
mounts, or file imports. Each feed receives its mounts and OS callback
explicitly. Native host access requires a `MountDir` capability.

## A mount reads a host directory

This follows [12_mount_dir.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/12_mount_dir.dart).
The example mounts a host directory and reads it through the sandbox. An OS
handler answers calls outside the mount. Native mount setup is described in
[Platforms and discovery](../api/filesystem-and-os.md#platforms-and-discovery).

Monty supplies Python's built-in `open`, `os` and `pathlib.Path`, so these
snippets register no host module. `OSAccess` answers OS requests such as
`os.getenv`. Both `open()` and `pathlib.Path` reach the mount through the
mount table. The pool and session lifecycle is described in
[Getting started](../getting-started/dart.md). Modes are `MountMode.overlay`
(the default, with feed-local writes), `MountMode.readOnly` (writes fail) and
`MountMode.readWrite` (writes persist). See [Modes and lifetime](#modes-and-lifetime).

```dart
import 'dart:io';

import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  final host = await Directory.systemTemp.createTemp('monty-mount');
  try {
    final note = File('${host.path}/note.txt');
    await note.writeAsString('from the host disk');

    final data = MountDir(
      hostPath: host.path,
      virtualPath: '/data',
      mode: MountMode.overlay,
      writeBytesLimit: 1_000_000,
    );
    try {
      await Monty.withPool(
        (pool) => pool.withSession((session) async {
          // The mount handles /data paths before the os: fallback.
          // OSAccess handles os.getenv here.
          final os = OSAccess(environ: {'APP_ENV': 'test'});
          final result = await session.feedRun(
            '''
import os
(open('/data/note.txt').read(), os.getenv('APP_ENV'))
''',
            mount: [data],
            os: os.call,
          );
          if (result case MontyTuple(:final items)) {
            print(items);
          } else {
            throw StateError('expected MontyTuple, got $result');
          }
        }),
      );
    } finally {
      data.close();
    }
  } finally {
    await host.delete(recursive: true);
  }
}
```

The output is `[MontyString(from the host disk), MontyString(test)]`.
`feedRun` returns the final Python expression as a `MontyValue`, here a
`MontyTuple` of two `MontyString` values, and printing a wrapper includes its
type name. `.dartValue` converts a result to a Dart value. See
[Values](../concepts/values.md) and
[Read and write memory files](../api/filesystem-and-os.md) for examples.
Overlay writes remain visible within their feed and leave the host files unchanged.

## Modes and lifetime

Source mounts run on process, FFI, `ffiWasm` and browser transports. The
default backend, `MontyBackend.platformDefault`, selects process on native
platforms and browser on the web. See [execution model](../concepts/security.md).
Paths outside a mount reach the fallback OS handler when `os:` supplies one.
See [Error hierarchy](../api/errors.md) for how sandbox
exceptions reach Dart.

| Mode | Mutation | Lifetime of writes |
| --- | --- | --- |
| `MountMode.readOnly` | Raises `PermissionError` with errno 30. | No writes. |
| `MountMode.overlay` (default) | Writes to a feed-local overlay. | Discarded at feed completion or disposal. |
| `MountMode.readWrite` | Writes through to the source or native directory. | Retained after the feed. |

A rename that leaves its mount fails with `OSError` and errno 18.

Each feed spends its own budgets. `writeBytesLimit` (default `null`,
unlimited) counts the bytes the feed writes, and a write over it fails with
`OSError` and the text `disk write limit of <size> exceeded`. The size is in
bytes below 1000 and in SI units (KB, MB, GB, TB) from 1000, so a limit
of `1000000` gives `disk write limit of 1 MB exceeded`. The counter ends with the feed, so
the next feed spends the same budget again. `memoryUsageLimit` (default 100000000
bytes) bounds the overlay it holds and the listings it serves, and a mount over
that budget fails with `MemoryError`.

Mixed native/source mount lists raise
`TransportFeatureNotYetSupportedException` with feature
`browser-directory-mounts` before acquisition or execution. Two source
mounts that share one `DirectorySource` cannot appear in one feed's `mount:`
list, so mount them in separate feeds, as Example 13 does. Native-only
mounts use [`MountDir`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/mount/mount_dir.dart) with its
`hostPath`. The refusal names the resolved transport, including `ffi` for
an FFI session. OPFS and user directory selection are separate capabilities.

A feed owns its mount table, source leases, overlay and write counter.
Mount close and source close prevent later admission. An admitted feed
retains its lease until completion or disposal. Mount close leaves its
source open.

The caller closes session-owned mounts and sources after interpreter work ends.
Each feed receives its mounts explicitly. Python globals and the established
working directory persist within the session, and mount lists and overlay
state are feed-specific. Source storage and OS callbacks run
in the isolate that owns the session. Python runs in the selected interpreter.

[19_browser_directory_source.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/19_browser_directory_source.dart) builds a source, reads its
tree and closes it. [13_browser_mounts.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/13_browser_mounts.dart) shows a read-only read, overlay
disposal and retained read-write writes on the default backend. It does not
test read-only write refusal. Both `browser` filenames name browser-compatible
source APIs, and the `dart run` commands execute on the native VM. Example 19
starts no interpreter.

## Routing, snapshots and cwd

[`MontySession.feedRun`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart),
[`OsHandler`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/host_answers.dart), and
[`FunctionSnapshot.resumeAuto`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/protocol/monty_snapshot.dart)
define routing and suspension behavior.

[`MontySession.loadSnapshot`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart) defines
how restored feeds receive new mount capabilities and preserve session state.
See [Suspend and restore](../api/suspend-and-resume.md).

The
[`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/core/monty_session.dart)
class documentation defines working-directory establishment and validation.
Until a directory is established, the first mount's virtual path supplies it,
and later feeds keep the established directory. Example 12 starts at `/data`.
Example 13 keeps `/readonly` when later feeds mount `/overlay` or `/data`.

## Import routing

The session module map answers registered host-module imports, stub requests
and host type-hint lookups before file imports, mounts or the OS handler. The
worker sends a stub request before it type checks a feed. Built-in modules such
as `json` and `math` resolve inside the interpreter. See [Host
type hints](../api/host-modules.md#host-type-hints) for target-specific results.

## Imports from files

Sandbox code can import `.py` modules and packages with an `__init__.py` from
the session working directory at the time of the import. That directory is the
only search location. There is no `sys.path`. A submodule `pkg.sub` searches
the package's `__path__` directories joined to the working directory. Relative
search paths and paths with NUL are skipped. The host tries the first 32 eligible
directories. Every dotted module component must be a valid identifier, or the
host skips the file search (`lib/src/core/host_answers_imports.dart:9`).

A registered host module takes priority over a file with the same name. For
each search directory, the host tries `name/__init__.py` before `name.py`
(`lib/src/core/host_answers_imports.dart:3`). Each candidate goes to the OS
handler as `Path.read_text`, with the candidate as a `MontyPath` in `args[0]`
and empty keyword arguments. The handler must return a `String` or
`MontyString`. Any other result raises `RuntimeError`. A candidate reaches the
mounts if the handler is absent or throws `OsCallNotHandledException`. A
`FileNotFoundError`, `NotADirectoryError`, `IsADirectoryError` or
`PermissionError` moves to the next candidate. Any other error raises at the
import (`lib/src/core/host_answers_imports.dart:50`).

A file module is cached for the session by its dotted name. A file changed after
its first import is not read again, including in later feeds. A module whose
body raises leaves the cache, so the next import runs it again. Use
`skipTypeCheck: true` on the feed for file imports. The type checker does not
read module files and reports `unresolved-import` for them.
