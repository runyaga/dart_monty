# Provision a native worker

Native process execution needs a worker executable. In-process FFI needs the
worker library. The [build hook](#build-hook) installs verified prebuilt
workers when the manifest lists the target. Supported target keys cover macOS
arm64, Linux x64 and arm64, Windows x64, and the iOS targets `ios-arm64`,
`ios-arm64-simulator` and `ios-x64-simulator`, which publish only the library.
The bundled release manifest is defined in
[`worker_manifest_data.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/worker/worker_manifest_data.dart).
Supported target keys do not imply that this release publishes an archive
for every key.
For iOS, enabling [`build_worker: true`](#build-hook) under
`hooks.user_defines.dart_monty` installs and bundles the prebuilt worker
library for the device or simulator.
See [FFI on iOS](deployment.md#ffi-on-ios).
Android is unsupported, and the hook builds no worker library for it. Other unlisted operating
systems are not guaranteed to be skipped when `build_worker: true`.

## Worker selection

An explicit `workerLocation` takes precedence. Under `dart run`, the locator
then tries the [verified per-user cache](#worker-cache-and-integrity) and the package-relative executable.
AOT applications use [self-relaunch](#self-relaunch) when the entrypoint arms it and the bundled
library resolves. An unresolved worker raises [`MontyCrashedError`](../api/errors.md).

On native Dart, the default backend `MontyBackend.platformDefault` resolves to
`MontyBackend.process`. `Monty.withPool` supplies a worker pool and
`pool.withSession` checks out a session backed by one worker. Both helpers close
their resource after the callback finishes. For package installation and SDK
requirements, start with [Install](../getting-started/install.md). For supported Python
features, execution settings and errors, see
[Run Python from Dart](../getting-started/dart.md).

This adapts the pool and session setup from [`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/01_one_shot.dart). Save it as
`bin/main.dart` and pass the worker executable path as its only argument.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main(List<String> args) async {
  final workerLocation = switch (args) {
    [final path] => path,
    _ => throw ArgumentError('pass one worker executable path'),
  };
  await Monty.withPool(
    (pool) => pool.withSession((session) async {
      print((await session.feedRun('6 * 7')).dartValue);
    }),
    workerLocation: workerLocation,
  );
}
```

```sh
dart run bin/main.dart /absolute/path/to/dart_monty_worker
```

Output: `42`. `feedRun` returns the `MontyValue` of the final expression and
not captured stdout. `MontyInt(42).dartValue` is the Dart integer `42`. See
[values](../concepts/values.md).

To use `MontyBackend.ffi`, set `backend: MontyBackend.ffi` on the pool and pass
the worker library file as `workerLocation`. Each session checkout also
requires `maxFeedDuration` or `maxTurnDuration` in `ResourceLimits`. See
[deployment](deployment.md#ffi-on-desktop).

## Build hook

The root application's `pubspec.yaml` opts into a bundled worker library:

```yaml
hooks:
  user_defines:
    dart_monty:
      build_worker: true
```

On builds with code assets enabled, including `dart run`, `dart test`, and
`dart build cli`, the hook first handles `build_wasm_host`, then attempts
eligible prebuilt worker installation. Installation failure aborts the hook.
With `build_worker: true`, the build receives a verified prebuilt worker
library when available, or a worker library from a native source build
otherwise. A source build needs the repository's Rust toolchain and native
sources.

The string-valued `worker_mirror` user define overrides the release mirror
for worker and library archives. A non-string, non-null value fails on an
eligible target. Downloads use SHA-256 verification.

The `dart` command writes analytics session state under the home directory.
If that write fails in a sandbox or a read-only home, prefix the command with
`DASH__SUPPRESS_ANALYTICS=true`, for example
`DASH__SUPPRESS_ANALYTICS=true dart run`. The build hook starts no Dart
process of its own.

## Optional wasm host

The in-process wasm backend runs the guest inside a Wasmtime host library that the build hook installs as a bundled native asset. The root pubspec opts in with `build_wasm_host: true` under `hooks.user_defines.dart_monty`:

```yaml
hooks:
  user_defines:
    dart_monty:
      build_wasm_host: true
```

With the define set, the hook fetches the host archive for the build target, verifies it against the bundled manifest hashes and adds it as a code asset. The build fails when the manifest has no published host for that target. Without the define or a `DMW_HOST_LIBRARY` override, selecting `MontyBackend.ffiWasm` throws a [`MontyBackendException`](../api/errors.md) that names the define when a host is published. When no host is published for the target, the exception names `DMW_HOST_LIBRARY` for a locally built host.

The separate `wasm_hosts` map of the bundled manifest determines which host archives are published. Its supported keys cover macOS arm64 and x64, Linux arm64 and x64, and Windows x64. The `worker_mirror` user define selects the mirror for host archives as it does for worker archives.

The FFI and process backends resolve no host symbol, and a consumer that does not set the define fetches no host archive.

On macOS the host loads under `dart test` and in AOT executables. It does not load under `dart run`. The standalone Dart VM's code-signing entitlements grant `allow-jit` but not `allow-unsigned-executable-memory`, and Wasmtime's generated code is not in MAP_JIT memory, so the kernel kills the process when that code runs.

Source: [`hook/build.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/hook/build.dart), [`lib/src/transport/worker/worker_manifest.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/worker/worker_manifest.dart), [`lib/src/transport/worker/worker_install.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/worker/worker_install.dart).

## Self-relaunch

Follows the `runMontyWorkerIfChild` entrypoint pattern in [`example.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/example.dart). Call
`runMontyWorkerIfChild(args)` as the first application operation.
Save this complete entrypoint as `bin/main.dart`:

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main(List<String> args) async {
  runMontyWorkerIfChild(args);
  await Monty.withPool(
    (pool) => pool.withSession((session) async {
      print((await session.feedRun('6 * 7')).dartValue);
    }),
  );
}
```

Enable the [build-hook opt-in](#build-hook) in the application's pubspec, then
run these commands from its root:

```sh
dart pub get
dart build cli --target=bin/main.dart -o build/cli
./build/cli/bundle/bin/main
```

Output: `42`. On Windows, run `build\cli\bundle\bin\main.exe`.
Ship the entire `build/cli/bundle` directory, including `lib/` alongside
`bin/`. Copying only the executable loses the worker library.

With ordinary application arguments, `runMontyWorkerIfChild(args)`
synchronously arms self-relaunch in the current isolate and returns. The parent
launches itself with exactly `--dart-monty-core-worker`. In that child
invocation the helper serves the binary protocol on stdin and stdout, then
exits without continuing into the application code. It needs no `await`.
A missing or unloadable library in child mode writes a diagnostic to stderr and
exits with status 78. Parent-side library resolution instead raises
`MontyCrashedError`, and an uncaught one exits the parent with status 255. The
armed state is isolate-local. Each secondary isolate that starts a pool must call
`runMontyWorkerIfChild` first.

## Repository builds write native workers

Published packages omit `tool/build_worker.sh`. In a source checkout, run
this command from `packages/dart_monty` with the pinned Rust toolchain:

```sh
bash tool/build_worker.sh
```

It writes the executable and library to `lib/src/bin/<os>-<arch>/`.
The executable is `dart_monty_worker`, with `.exe` on Windows.

## Flutter macOS

The repository embedding script installs a helper at
`<App>.app/Contents/Helpers/dart_monty_worker`. From `packages/dart_monty`,
provide a verified arm64 worker and its expected release digest:

```sh
bash tool/flutter_macos/embed_worker.sh \
  --worker /absolute/path/to/dart_monty_worker \
  --sha256 "$WORKER_SHA256" \
  --app /absolute/path/to/App.app \
  --resign-app
bash tool/flutter_macos/embed_worker.sh --check /absolute/path/to/App.app
```

The script verifies the digest, requires a thin arm64 Mach-O executable,
copies it, and signs it. `--resign-app` reseals an already signed application.
An Xcode phase that precedes app signing omits that flag and can use
the BUILT_PRODUCTS_DIR and CONTENTS_FOLDER_PATH environment variables instead of `--app`.

Pass the installed helper's absolute path as `workerLocation`. The locator
does not search `Contents/Helpers`. Check mode requires an executable helper
with a valid signature.

## Worker cache and integrity

The hook installs a manifest-selected archive into a per-user cache. A
manifest with an empty targets map installs no prebuilt worker.
[`workerCacheRoot`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/worker/worker_cache.dart) defines
cache placement, and [`WorkerFingerprint`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/src/transport/worker/worker_fingerprint.dart)
defines its fingerprint.

## Downloaded workers

Published workers have no developer signature or notarization. The macOS
linker supplies only an ad hoc signature. SHA-256 verification provides the
integrity check.

Platform probes establish the following behavior:

- A worker written by Dart `HttpClient` on macOS has no
  `com.apple.quarantine` attribute and starts normally. `spctl --assess`
  rejects its ad hoc signature. `Process.run` also starts a worker after a
  quarantine attribute is set manually. The probe has no desktop session,
  so it does not cover Finder launch dialogs.
- A worker written by Dart `HttpClient` on Windows has no `Zone.Identifier`
  stream. Browser downloads carry that Mark of the Web. `Process.run` starts
  a copy with `ZoneId=3`, while `Start-Process` can reject it until
  `Unblock-File` removes the mark. The package uses `Process.start`, which
  calls CreateProcess as `Process.run` does.
- A downloaded Linux worker starts normally. The probe identifies no
  quarantine mechanism.

The build hook receives `HOME` and `PATH` on macOS and Linux. On Windows the
Dart hooks runner allowlist passes `USERPROFILE`, `SYSTEMROOT`, `TEMP`, and
`TMP` and omits `LOCALAPPDATA`, so `workerCacheRoot` falls back to
`%USERPROFILE%\AppData\Local` when `LOCALAPPDATA` is absent.
