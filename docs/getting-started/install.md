# Installation

Use Dart `^3.10.0`. Install from pub.dev:

```bash
dart pub add dart_monty
```

The command selects a package version and writes its constraint to
`pubspec.yaml`. See the package
[`pubspec.yaml`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/pubspec.yaml)
for the package version and the generated documentation banner for the upstream
pin. [Package versioning](../reference/versioning.md) defines the mapping.

Run `dart pub get` after a manual edit to `pubspec.yaml`.

Import `package:dart_monty/dart_monty.dart` for the supported API. The
[export list](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/lib/dart_monty.dart)
contains the application declarations.

Continue with [Run Python from Dart](dart.md).

## Platform Requirements

See [Deployment](../reference/deployment.md) for supported platforms, backend selection and
platform requirements. Release checks cover desktop and server VM on Linux x64 and arm64,
macOS arm64 and Windows x64, Chrome and Firefox under dart2js and dart2wasm,
iOS with the in-process FFI backend, and Safari under dart2js.
iOS release checks run on the simulator. Android is outside the release checks.

### Native desktop and server

The build hook installs a verified prebuilt worker when the bundled manifest
lists the target. For another target, supply a worker executable with
`Monty.withPool(workerLocation: ...)` or `Monty.start(workerLocation: ...)`.
See [native worker provisioning](../reference/native-worker.md#worker-selection) for
an explicit-location example and repository build instructions.
[`example/native/bin/main.dart`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/example/native/bin/main.dart)
is a minimal native package entry point.

Published packages omit the repository worker-build script. Native mounts
also need the mount library. Set `build_worker: true` under
`hooks.user_defines.dart_monty` in the root `pubspec.yaml` to install the
verified prebuilt library. See [Deployment](../reference/deployment.md#native-assets).

### iOS

Set `build_worker: true` under `hooks.user_defines.dart_monty` in the root
pubspec and select `MontyBackend.ffi`. The build hook bundles the in-process
worker library for the iOS device or simulator target. It builds from
source on the Mac that builds the app, so depend on the repository through
git or a path and install the pinned Rust toolchain. Other platforms use the
pub.dev package.
Supply a feed or turn duration limit at checkout. See
[iOS deployment](../reference/deployment.md#ffi-on-ios).

### Browser assets

The browser needs no extra build or download. The package's `lib/assets` contains
the Web Worker and WASM assets. The module is built with
`bash tool/build_worker_wasm.sh` and not tracked in git. Serve or bundle
them as below.

### Flutter Web

Flutter bundles the assets declared in the package’s `pubspec.yaml`
automatically. The application needs no additional asset stanza.

The worker loads when a pool starts. [Deployment](../reference/deployment.md) describes
browser worker messaging.

### Plain Dart web

Serve `dart_monty_worker.js` and `dart_monty_worker.wasm` from
the package's `lib/assets` directory at the URL path
`packages/dart_monty/assets/`.
To serve another directory, pass its URL as `workerLocation` to
`Monty.start` or `Monty.withPool`. Keep both assets in that directory.
