# dart_monty

<p align="center">
  <img src="https://raw.githubusercontent.com/runyaga/dart_monty/v0.150.0-rc.2/docs/assets/dart_monty.jpg" alt="dart_monty" width="280">
</p>

[![CI](https://github.com/runyaga/dart_monty/actions/workflows/ci.yaml/badge.svg)](https://github.com/runyaga/dart_monty/actions/workflows/ci.yaml)
[![Pages](https://github.com/runyaga/dart_monty/actions/workflows/pages.yaml/badge.svg)](https://runyaga.github.io/dart_monty/)
[![codecov](https://codecov.io/gh/runyaga/dart_monty/graph/badge.svg)](https://codecov.io/gh/runyaga/dart_monty)

`dart_monty` runs restricted Python from Dart and Flutter on native and web
platforms through process workers, browser workers and in-process FFI.

## Installation

```bash
dart pub add dart_monty
```

## Quick start

This example uses the native desktop and server defaults described in
[Run Python from Dart](https://runyaga.github.io/dart_monty/concepts/resource-limits.html#defaults).
Other platforms need the setup under [Platform support](#platform-support), and
FFI also needs a feed or turn duration limit.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main() => Monty.withPool(
  (pool) => pool.withSession((session) async {
    await session.feedRun('x = 41');
    final value = await session.feedRun('x + 1');
    print(value);
    print(value.dartValue);
  }),
);
```

Output:

```text
MontyInt(42)
42
```

`withPool` and `withSession` await their callbacks and close the pool and
session afterward. The second feed uses `x` from the first. `feedRun` returns
the last expression as a `MontyValue`, and a feed that is only an assignment
returns `MontyNone()`. See
[how results print](https://runyaga.github.io/dart_monty/concepts/values.html#conversion-and-printing-table).

Continue with [Run Python from Dart](https://runyaga.github.io/dart_monty/getting-started/dart.html) for inputs,
host functions, files, and error handling. [Configure execution](https://runyaga.github.io/dart_monty/api/pools.html)
covers pool, session, and feed options.

## Platform support

Native desktop and server targets use process workers by default. The build
hook installs a verified prebuilt worker when the manifest lists the target.
Otherwise, supply a worker executable through `workerLocation`. See
[Installation](https://runyaga.github.io/dart_monty/getting-started/install.html) and [Native worker](https://runyaga.github.io/dart_monty/reference/native-worker.html).

Release checks cover desktop and server VM on Linux x64 and arm64,
macOS arm64 and Windows x64, Chrome and Firefox under dart2js and dart2wasm,
iOS with the in-process FFI backend, and Safari under dart2js.
iOS release checks run on the simulator. Android is outside the release checks.

Desktop `MountDir(hostPath:)` and `MontyBackend.ffi` need the native mount
service and FFI library. Set `build_worker: true` under
`hooks.user_defines.dart_monty` in the root `pubspec.yaml`. The build hook
installs verified prebuilt libraries for linux-x64, linux-arm64, macos-arm64
and windows-x64 without a Rust toolchain.

```yaml
hooks:
  user_defines:
    dart_monty:
      build_worker: true
```

`DirectorySource.memory` and `OSAccess` need no native mount library. They
run on whichever backend the app already provisions.

Browsers use the package's Web Worker and WASM assets. Flutter web bundles
them automatically. Other web deployments serve both files together and
pass their directory URL as `workerLocation`. iOS uses `MontyBackend.ffi` with
the same `build_worker: true` setting, and there the build hook compiles the
worker from repository sources, so iOS apps use a git or path
dependency on this repository and need a Rust toolchain on the Mac that builds
the app.

In-process FFI requires a feed or turn duration limit and uses cooperative
memory checks. See [Deployment](https://runyaga.github.io/dart_monty/reference/deployment.html) for backend recipes
and [Execution model](https://runyaga.github.io/dart_monty/concepts/security.html) for fault boundaries.

## Documentation

[Documentation](https://runyaga.github.io/dart_monty/)

[Execution API](https://runyaga.github.io/dart_monty/api/pools.html)
covers pool configuration. See [host-side testing](https://runyaga.github.io/dart_monty/api/testing.html)
for the opt-in testing library.

## License

The package uses the [MIT License](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/LICENSE).
