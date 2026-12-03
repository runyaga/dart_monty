# Host directory mounts

`MountDir` maps an opened native host directory to a virtual path. Import
`package:dart_monty/dart_monty.dart` to use it and [`OSAccess`](os-access.md).
[`DirectorySource`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/mount/directory_source.dart) holds a
directory tree in memory, and `MountDir.fromSource` maps that tree to a
virtual path on process, FFI, `ffiWasm` and browser transports. See
[In-memory directory sources](#in-memory-directory-sources).

## A mount reads a host directory

This follows [12_mount_dir.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/12_mount_dir.dart).
The example mounts a host directory and reads it through the sandbox. An OS
handler answers calls outside the mount. Native mount setup is described in
[Platforms and discovery](#platforms-and-discovery).

Monty supplies Python's built-in `open`, `os` and `pathlib.Path`, so these
snippets register no host module. `OSAccess` answers OS requests such as
`os.getenv`. Both `open()` and `pathlib.Path` reach the mount through the
mount table. The pool and session lifecycle is described in
[Getting started](../user/getting-started.md). Modes are `overlay` (the
default, with feed-local writes), `read-only` (writes fail) and `read-write`
(writes persist). See [Modes and lifetime](#modes-and-lifetime).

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
      mode: 'overlay',
      writeBytesLimit: 1_000_000,
    );
    try {
      await Monty.withPool(
        (pool) => pool.withSession((session) async {
          // The mount handles /data paths before the os: fallback.
          // OSAccess handles os.getenv here.
          final os = OSAccess(environ: {'APP_ENV': 'test'});
          final result = await session.feedRun(
            "import os\n(open('/data/note.txt').read(), os.getenv('APP_ENV'))",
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
type name. `.dartValue` converts a result to a Dart value, as the next snippet
does. See [Values](../user/values.md). Overlay writes remain visible within their feed and leave the host files unchanged.

## Construction and lifetime

[`MountDir`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/mount/mount_dir.dart) defines construction,
capability ownership, access modes, budgets, close behavior, and finalization.

## In-memory directory sources

[`DirectorySource`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/mount/directory_source.dart) holds a
directory tree in memory. It is exported by
`package:dart_monty/dart_monty.dart`.

This follows [19_browser_directory_source.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/19_browser_directory_source.dart)
and [13_browser_mounts.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/13_browser_mounts.dart).
The read-write mount retains Python writes in the source. After the awaited
write feed completes, later feeds and `source.tree()` see the written bytes.
For an in-memory source, persistence means retention in that source and never
a save to host disk.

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
      mode: 'read-write',
    );
    try {
      await Monty.withPool(
        (pool) => pool.withSession((session) async {
          final result = await session.feedRun(
            'from pathlib import Path\n'
            "Path('/data/scratch/answer.txt').write_text('kept')\n"
            "Path('/data/notes/readme.txt').read_text()",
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

The text operations of a source mount read and write UTF-8 bytes.

`DirectorySource.memory` takes the seed files, the seed directories and the
storage limit (`storageBytesLimit`). The seed collections default to empty, and the storage limit
defaults to 100000000 bytes.

A seed path is relative to the root directory and may hold Unicode. The
empty string `''` names the root, so `directories` accepts it and `files`
rejects it. An absolute path, a path with an empty, a `.` or a `..`
component, with a NUL, with a trailing slash or with an unpaired surrogate,
a path named as both file and directory, and an entry placed under a file
raise `ArgumentError`. A negative limit, a limit above 2^53, a file byte
outside 0..255 and a seed above the limit raise `RangeError`. The `RangeError` for a seed above
the limit names the limit and the charge reached when the bound refuses the
seed. That charge is at least the limit plus one and at most the full total.

The limit bounds the retained contents of the source:

```text
Each non-root entry:
  256 + UTF-8 byte length of its canonical relative path

Each file:
  its entry charge + its byte length

Root directory:
  0
```

An implicit parent directory counts once, and an empty directory counts. The
storage bound is checked before the source copies anything.

Construction copies the caller's collections and bytes. A tree copies the
bytes again and publishes unmodifiable collections, so a later change to the
caller's map or buffer cannot reach the tree. A
[`DirectoryTree`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/protocol/mount/directory_tree.dart)
maps each file path to its bytes and lists the directory paths. Tree paths are
canonical root-relative paths, the root directory is `''`, and every parent
directory appears in the tree.

`DirectorySource.tree()` acquires the directory while it copies the files and
releases it before returning. `close()` prevents later tree calls, and a tree
returned before close remains usable. Repeated calls to `close()` succeed. A
tree call after `close()` raises `StateError`. The source has no finalizer: an
explicit close stops later use, and the garbage collector reclaims a source
that no caller holds.

## Modes and lifetime

Source mounts run on process, FFI, `ffiWasm` and browser transports. The
default backend, `MontyBackend.platformDefault`, selects process on native
platforms and browser on the web. See [execution model](execution-model.md).
Paths outside a mount reach the fallback OS handler when `os:` supplies one.
See [Error hierarchy](../deep-dives/error-hierarchy.md) for how sandbox
exceptions reach Dart.

| Mode | Mutation | Lifetime of writes |
| --- | --- | --- |
| `read-only` | Raises `PermissionError` with errno 30. | No writes. |
| `overlay` (default) | Writes to a feed-local overlay. | Discarded at feed completion or disposal. |
| `read-write` | Writes through to the source or native directory. | Retained after the feed. |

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
mounts use [`MountDir`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/mount/mount_dir.dart) with its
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

[19_browser_directory_source.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/19_browser_directory_source.dart) builds a source, reads its
tree and closes it. [13_browser_mounts.dart](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/13_browser_mounts.dart) shows a read-only read, overlay
disposal and retained read-write writes on the default backend. It does not
test read-only write refusal. Both `browser` filenames name browser-compatible
source APIs, and the `dart run` commands execute on the native VM. Example 19
starts no interpreter.

## Routing, snapshots and cwd

[`MontySession.feedRun`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty_session.dart),
[`OsHandler`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/host_answers.dart), and
[`FunctionSnapshot.resumeAuto`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/protocol/monty_snapshot.dart)
define routing and suspension behavior.

[`MontySession.loadSnapshot`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty_session.dart) defines
how restored feeds receive new mount capabilities and preserve session state.
See [Suspend and restore](../user/suspend-and-restore.md).

The
[`MontySession`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/monty_session.dart)
class documentation defines working-directory establishment and validation.
Until a directory is established, the first mount's virtual path supplies it,
and later feeds keep the established directory. Example 12 starts at `/data`.
Example 13 keeps `/readonly` when later feeds mount `/overlay` or `/data`.

The mount is not the first thing an import reaches: the session's module map
answers the `import` of a host module, and the stub request the worker sends
before it type checks a feed, before the mount sees them. See
[host modules](host-modules.md).

## Platforms and discovery

The class and session signatures compile on every backend.
[`MountDir`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/mount/mount_dir.dart) defines native-only
construction behavior. [`OSAccess`](https://github.com/runyaga/dart_monty/blob/v0.140.0/lib/src/core/mount/os_access.dart) remains
available on browser backends.

Native `MountDir(...)` needs the mount library from the `build_worker: true`
build-hook code asset, or one beside the package worker in
`lib/src/bin/<os>-<arch>/`. The constructor throws `UnsupportedError` when
that library is missing, and Example 12 catches it and prints `skipping: ...`.
See [Deployment](../user/deployment.md). `MountDir.fromSource(...)` has no
native requirement.

Sandbox filesystem exceptions retain upstream types and messages. Mixed-list
refusal and the list-only `mount:` parameter are deliberate differences from
upstream's binding. Native host-directory budgets belong to `monty-fs`.
The Dart source-mount table enforces source-mount write and memory budgets,
and `DirectorySource.memory` separately bounds retained source storage.

See [execution model](execution-model.md) for synchronous host-call behavior
and the separation of mount budgets from worker interpreter memory limits.
