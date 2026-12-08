# Deploy workers and assets

Release checks cover desktop and server VM on Linux x64 and arm64,
macOS arm64 and Windows x64, Chrome and Firefox under dart2js and dart2wasm,
iOS with the in-process FFI backend, and Safari under dart2js.
iOS release checks run on the simulator. Android is outside the release checks.
A browser on a desktop uses the browser backend. Process and FFI backends
are unsupported on web, and the browser backend is unsupported in native
applications. An unsupported selection raises `MontyBackendException`
without creating resources.

See [installation](../getting-started/install.md) for dependencies and browser assets, and
[native worker provisioning](../reference/native-worker.md) for native artifacts.

## Process worker on desktop

`MontyBackend.process` runs Python in a separate process. It is the native
default. Each channel starts a worker process, and `workerLocation` can
select an explicit executable.

This follows the pool lifecycle in
[`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/01_one_shot.dart) and bounded execution
in [`09_session_settings.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/09_session_settings.dart).

Both recipes use the callback lifecycle and result conversion described in
[how results print](../concepts/values.md#conversion-and-printing-table). The feed result
passes through both callbacks to `value`. Settings that these recipes omit keep
the [walkthrough defaults](../concepts/resource-limits.md#defaults).
For the meaning of a turn, timeout expiry, pool capacity (including with FFI)
and checkout waiting, see [execution settings](../api/pools.md) and the
[execution model](../concepts/security.md).

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() async {
  final value = await Monty.withPool(
    (pool) => pool.withSession(
      (session) => session.feedRun('6 * 7'),
      limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)),
    ),
    maxProcesses: 1,
    checkoutTimeout: const Duration(seconds: 5),
    backend: MontyBackend.process,
  );
  print(value.dartValue);
}
```

Output: `42`. [`pool_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/pool_test.dart) covers backend
selection, bounded execution, and closure.
[`isolation_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/isolation_test.dart) covers process
isolation and PID reporting.

## Process worker on server

Use the [desktop process recipe](#process-worker-on-desktop) on native servers.
Provision the executable for the server's OS and architecture. The same
`MontyBackend.process`, `workerLocation`, and pool capacity settings apply.
[`pool_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/pool_test.dart) and
[`isolation_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/isolation_test.dart) cover this backend.

## FFI on desktop

`MontyBackend.ffi` runs Python in a native thread inside the application
process. Each checkout requires `maxFeedDuration` or `maxTurnDuration`.
A checkout without either raises `ArgumentError`.

The build hook installs the FFI library with the prebuilt worker when
`build_worker: true` is set and the bundled manifest lists the host target
and its library. Without `workerLocation`, FFI loads the bundled native asset
first, then falls back to the library beside the package worker at
`lib/src/bin/<os>-<arch>/`. Otherwise, pass `workerLocation` as the path to
the shared library file: `libdart_monty_worker.dylib` on macOS,
`libdart_monty_worker.so` on Linux, or `dart_monty_worker.dll` on Windows.
The path must name the library file, not its directory or the worker executable.

This adapts the process recipe above to the FFI backend and takes the shared
library path as its only command-line argument.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main(List<String> args) async {
  final workerLocation = switch (args) {
    [final path] => path,
    _ => throw ArgumentError('pass one shared library path'),
  };
  final value = await Monty.withPool(
    (pool) => pool.withSession(
      (session) => session.feedRun('6 * 7'),
      limits: const ResourceLimits(maxTurnDuration: Duration(seconds: 2)),
    ),
    workerLocation: workerLocation,
    maxProcesses: 1,
    checkoutTimeout: const Duration(seconds: 5),
    backend: MontyBackend.ffi,
  );
  print(value.dartValue);
}
```

Save this as `bin/main.dart`. After obtaining the library as described above,
run this macOS example with its absolute path:

```sh
dart run bin/main.dart /absolute/path/to/libdart_monty_worker.dylib
```

On Linux or Windows, pass the corresponding shared library file listed above.
To use automatic asset lookup instead, remove `workerLocation: workerLocation`, the
argument switch, and the path argument.

Output: `42`. FFI duration and memory limits are cooperative. A native abort
can end the application. Use process workers for process isolation or hard
interpreter memory bounds. See [memory accounting](../concepts/resource-limits.md#in-process-memory-limits).
[`pool_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/pool_test.dart) and
[`isolation_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/isolation_test.dart) cover FFI selection
and its lack of transport isolation.

## FFI on server

Use the [desktop FFI recipe](#ffi-on-desktop) with a library for the server's
OS and architecture. The build hook supplies the prebuilt library under the
same manifest and `build_worker: true` conditions as on desktop. Otherwise,
pass the shared library file path as `workerLocation`. The same duration requirement and cooperative memory
limits apply. [`pool_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/pool_test.dart) and
[`isolation_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/isolation_test.dart) cover this backend.

## FFI on iOS

The default backend selects FFI on iOS, and `MontyBackend.process` raises
`MontyBackendException` there. Set `build_worker: true` under
`hooks.user_defines.dart_monty` in the root pubspec. The build hook installs
the verified prebuilt library for the `ios-arm64`, `ios-arm64-simulator` and
`ios-x64-simulator` targets and bundles it as a code asset. iOS targets
publish no worker executable. A repository checkout whose manifest lists no
targets compiles the library from `native/worker`, which needs the Rust
toolchain pinned in `native/rust-toolchain.toml` with the iOS targets. The backend loads the
library in-process with `Isolation.none`. Each checkout requires
`maxFeedDuration` or `maxTurnDuration` in `ResourceLimits`.
The browser worker assets are declared for web builds only, so a repository
checkout without the untracked `dart_monty_worker.wasm` builds for iOS with
Flutter 3.41 or later. Earlier Flutter releases ignore the platform filter and
need the file, which `tool/build_worker_wasm.sh` builds.
Release checks use the iOS simulator.

## Browser worker on web

Try it live: [home demo](https://runyaga.github.io/dart_monty/demos/index.html) and [compatibility ladder](https://runyaga.github.io/dart_monty/demos/index.html).

Browser pools select `MontyBackend.browser` by default. Serve the worker
JavaScript and WASM assets together, or pass their directory URL as
`workerLocation`. See [plain Dart web setup](../getting-started/install.md#plain-dart-web).

| Browser | Dart compilation targets |
|---|---|
| Chrome | dart2js, dart2wasm |
| Firefox | dart2js, dart2wasm |
| Safari | dart2js |

[`pool_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/pool_test.dart) covers browser backend
selection. [`isolation_test.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/test/demo/isolation_test.dart) covers
Web Worker isolation.

## Flutter Web

Flutter bundles the worker assets declared by the package's `flutter.assets`
stanza. Asset lookup tries `assets/packages/dart_monty/lib/assets`, then
`packages/dart_monty/assets`. See [Flutter web installation](../getting-started/install.md#flutter-web).

### Browser worker messaging

The worker transfers response buffers through `postMessage` and uses
unshared WASM memory. It requires neither `SharedArrayBuffer` nor COOP/COEP
headers for cross-origin isolation.

## Native assets

The build hook installs verified workers for manifest targets. Native mounts
also require the mount library. Dart's native-assets toolchain bundles it
when the root package opts in. Run `dart pub get`, then invoke the build.
See the [build hook configuration](../reference/native-worker.md#build-hook).

### AOT-compiled standalone binaries

Use the complete [self-relaunch recipe](../reference/native-worker.md#self-relaunch).
Ship the generated bundle's `bin/` and `lib/` directories together.
For a Flutter macOS bundle, use the [helper embedding recipe](../reference/native-worker.md#flutter-macos).
