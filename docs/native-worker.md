# Provision a native worker

Native process execution needs a worker executable. In-process FFI needs the
worker library. The build hook installs verified prebuilt workers when the
manifest lists the target. Supported target keys cover macOS arm64, Linux
x64 and arm64, and Windows x64.
For iOS, `build_worker: true` under `hooks.user_defines.dart_monty`
builds and bundles the in-process FFI library for the device or simulator.
The hook returns without native assets for other operating systems.

## Worker selection

An explicit `workerLocation` takes precedence. Under `dart run`, the locator
then tries the verified per-user cache and the package-relative executable.
AOT applications use self-relaunch when the entrypoint arms it and the bundled
library resolves. An unresolved worker raises `MontyCrashedError`.

This adapts [`01_one_shot.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/01_one_shot.dart). Save it as
`bin/main.dart` and pass the worker executable path as its only argument.

```dart
import 'package:dart_monty/dart_monty.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) throw ArgumentError('pass one worker executable path');
  await Monty.withPool(
    (pool) => pool.withSession((session) async {
      print((await session.feedRun('6 * 7')).dartValue);
    }),
    workerLocation: args.single,
  );
}
```

```sh
dart run bin/main.dart /absolute/path/to/dart_monty_worker
```

Output: `42`. For `MontyBackend.ffi`, the same parameter selects a native
library. See [deployment](user/deployment.md#ffi-on-desktop).

## Build hook

The root application's `pubspec.yaml` opts into a bundled worker library:

```yaml
hooks:
  user_defines:
    dart_monty:
      build_worker: true
```

The hook attempts prebuilt worker installation for an eligible target, then
evaluates `build_worker`. Installation failure aborts the hook.
With `build_worker: true`, `dart build cli` receives a verified prebuilt
library when available, or a library from a native source build otherwise.
A source build needs the repository's Rust toolchain and native sources.

The string-valued `worker_mirror` user define overrides the release mirror
for worker and library archives. A non-string, non-null value fails on an
eligible target. Downloads use SHA-256 verification.

## Optional wasm host

The in-process wasm backend runs the guest inside a Wasmtime host library that the build hook installs as a bundled native asset. The root pubspec opts in with `build_wasm_host: true` under `hooks.user_defines.dart_monty`:

```yaml
hooks:
  user_defines:
    dart_monty:
      build_wasm_host: true
```

With the define set, the hook fetches the host archive for the build target, verifies it against the bundled manifest hashes and adds it as a code asset. The build fails when the manifest has no published host for that target. Without the define, selecting `MontyBackend.ffiWasm` throws a `MontyBackendException` that names the define when a host is published. When no host is published for the target, the exception names `DMW_HOST_LIBRARY` for a locally built host.

The bundled manifest determines which host archives are published. The `worker_mirror` user define selects the mirror for host archives as it does for worker archives.

The FFI and process backends resolve no host symbol, and a consumer that does not set the define fetches no host archive.

On macOS the host loads under `dart test` and in AOT executables. It does not load under `dart run`. The standalone Dart VM's code-signing entitlements grant `allow-jit` but not `allow-unsigned-executable-memory`, and Wasmtime's generated code is not in MAP_JIT memory, so the kernel kills the process when that code runs.

Source: `hook/build.dart`, `lib/src/transport/worker/worker_manifest.dart`, `lib/src/transport/worker/worker_install.dart`, `test/legacy/core/hook/worker_hook_opt_in_test.dart`, the in-process WASM backend decision.

## Self-relaunch

Follows [`example.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/example/core/example.dart). Call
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

The parent launches itself with `--dart-monty-core-worker`. The child uses
stdin and stdout for the binary protocol and exits when the worker stops.
A missing or unloadable library writes a diagnostic to stderr and exits 78.
`runMontyWorkerIfChild` writes setup diagnostics and corrective actions to
stderr for child startup failures. The armed state is
isolate-local. Each secondary isolate that starts a pool must call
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
[`workerCacheRoot`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/lib/src/transport/worker/worker_cache.dart) defines
cache placement, and [`WorkerFingerprint`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/lib/src/transport/worker/worker_fingerprint.dart)
defines its fingerprint.

## Downloaded workers

Published workers have no developer signature or notarization. The macOS
linker supplies only an ad hoc signature. SHA-256 verification provides the
integrity check.

Platform probes establish the following behavior:

- A worker written by Dart `HttpClient` on macOS has no
  `com.apple.quarantine` attribute and starts normally. `spctl --assess`
  rejects its ad hoc signature. `Process.run` also starts a worker after a
  quarantine attribute is added manually. The probe has no desktop session,
  so it does not cover Finder launch dialogs.
- A worker written by Dart `HttpClient` on Windows has no `Zone.Identifier`
  stream. Browser downloads carry that Mark of the Web. `Process.run` starts
  a copy with `ZoneId=3`, while `Start-Process` can reject it until
  `Unblock-File` removes the mark. The package uses `Process.start`, which
  calls CreateProcess as `Process.run` does.
- A downloaded Linux worker starts normally. The probe identifies no
  quarantine mechanism.

The build hook receives `HOME` and `PATH` on macOS and Linux. On Windows it
also receives `LOCALAPPDATA`, `USERPROFILE`, `SYSTEMROOT`, `TEMP`, and `TMP`.
