## 0.160.0

### Added

- Declared host callables bind Python arguments with CPython 3.14 rules for positional-only, keyword-only, `*args` and `**kwargs` parameters. An omitted argument stays distinct from an explicit `None`.
- A declared `async` host callable crosses into Python as a coroutine. Python awaits it. A callable declared to return `HostTypes.none` completes as `None`.
- Each feed owns its pending host calls. A feed end, a session close or a cancel runs every registered `onCancel` hook once and refuses a result that arrives afterwards.
- `HostBindings` registers declared functions and modules for a session. Checkout evaluates recipe defaults, runs module factories once, freezes the declaration set and adds declared callables to the session stubs.
- `DuplicateHostDeclaration`, `UndeclaredHostCallable` and `HostStubCollision` report invalid registrations at checkout. `FrozenHostDeclaration` reports a later registration or value that collides with a declared name.
- `HostBindings.classes` declares host classes with separate class and instance views. Constructors and methods bind through the same declared signatures as free functions, fields and attributes convert through their declared types, and generated stubs include each declared class.
- Declared receivers and bound methods are validated on every crossing into Python, including values reached through `HostTypes.any`. A bound method whose declared receiver is not registered with the checkout raises `UndeclaredHostCallable`.
- Handler-free `HostCallableShape`, `HostParameter`, `HostDefault` and `HostType` metadata supports immutable inspection.
- Host descriptors convert callback arguments and results with type validation. Nested unions prefer alternatives that decode without coercion.
- `HostSignature` and `HostParameters` construct typed callback products and reject invalid signature metadata with `InvalidHostDeclaration`. The declaration builders are for generated host bindings. Hand-written host functions use `ExternalFunction`, `ExternalModule` and `HostClass`.
- With `build_worker: true`, iOS device and simulator builds install a verified prebuilt worker library from the release, so an iOS app uses the pub.dev package with no Rust toolchain. The worker manifest gains the library-only targets `ios-arm64`, `ios-arm64-simulator` and `ios-x64-simulator`.
- `MontyFloat.fromBits(BigInt bits)` preserves explicit IEEE 754 NaN signs and payloads in host callback results on every compiler, matching upstream. Plain Dart double NaNs remain canonical.

### Changed

- Eager getter snapshots, validation and class views belong to one checkout. One arena write reads a declared class getter once.
- Declared function values require checkout registration at arena writes, including nested containers, module attributes and eager host attributes. An unregistered declared function raises `UndeclaredHostCallable`.
- Registered declared function values retain their declared wire path and resolve to their original executables when returned from Python.
- At arena write, a function node whose wire name matches a declared function path raises `FrozenHostDeclaration` unless it represents that declared function. This includes raw `ExternalFunction` values and raw or declared `BoundMethod` values. Other raw registration and collision rules are unchanged.
- Pins upstream monty v1.6.0.
- Wrong-kind dump loads throw `MontyRuntimeError` with the upstream message and finish the receiving session.

### Fixed

- A host callback result that holds a container converts its elements in order, so Python sees the earlier element's error, as in upstream 1.6.0.
- Equal dicts hash equally on dart2js and dart2wasm at any size. Entry hashes combine modulo 2^30, so the sum stays exact and independent of entry order.
- Recipe defaults reject empty IDs and negative versions. Literal descriptors reject non-scalar bases and empty value lists.
- `typing.get_type_hints` returns declared parameter and return hints for declared host callables. Nested union hints deduplicate equal members recursively and collapse single members. Raw callables retain empty hints.
- The host stub scanner binds `type` alias statements and accepts adjacent string literals. It refuses `async` before `class` or `if`, parenthesised `import` lists, malformed `type` statements and assignment to a hard keyword.
- On iOS, `MontyBackend.platformDefault` selects the in-process FFI backend instead of a worker process, which iOS cannot start and which left `Monty.start` waiting. `MontyBackend.process` on iOS raises `MontyBackendException` before acquiring resources.
- Checkouts on any pool with `Isolation.none`, including the iOS default, require `maxFeedDuration` or `maxTurnDuration`.
- The browser worker assets are declared for web builds only, so native Flutter apps no longer bundle the 18 MB worker module, and a repository checkout without the untracked `dart_monty_worker.wasm` builds for iOS with Flutter 3.41 or later.
- On iOS, a mount refusal for a default session names the FFI backend that runs it.
- A value passed to a host function both positionally and by keyword decodes as one Dart object in `FunctionSnapshot.args` and `kwargs`, on original and restored snapshots.
- Default class ids no longer keep a `HostClass` alive. A reachable `HostClass` keeps its id.

- `flutter test` works in apps with a git or path dependency on dart_monty when the release WebAssembly asset is absent. A browser session that cannot fetch the WebAssembly worker fails with HTTP 404 and names the missing file and how to provide it.

## 0.150.0

### Breaking

- `MontySession.feedRun()` and `FakeMontySession.feedRun()` now accept `Map<String, MontyValue> inputs = const {}`, `Map<String, MontyValue> externalLookup = const {}`, and `List<MountDir> mount = const []`.
- `MontySession.feedStart()` and `FakeMontySession.feedStart()` now accept `Map<String, MontyValue> inputs = const {}`, `Map<String, MontyValue> externalLookup = const {}`, and `List<MountDir> mount = const []`.
- `MontySession.loadSnapshot()` and `FakeMontySession.loadSnapshot()` now accept `List<MountDir> mount = const []` and `Map<String, MontyValue> externalLookup = const {}`.
- `OSAccess()` now accepts `List<AbstractFile> files = const []` and `Map<String, String> environ = const {}`. Explicit null is no longer accepted for these parameters. Collection ownership and live lookup behavior are unchanged.
- `ExternalFunction` replaces `MontyHostFunction` in constructors, annotations, and patterns. No compatibility alias ships. Function nodes, dispatch names, callback conversion and docstrings retain their wire behaviour. Dart diagnostic representations use `ExternalFunction`.
- `externalModules` map values are `ModuleRegistration`. Wrap a module in
  `ModuleRegistration.module(...)` and a factory in
  `ModuleRegistration.factory(...)`. A bare module or factory as a map value
  is a compile error.
- Pass `MontyExceptionValue` messages and attributes with `message:` and `attributes:`. Pass `StatResult.fileStat` and `StatResult.dirStat` permissions and timestamps with `mode:` and `mtime:`. Defaults and absent-message behaviour are unchanged.
- Native mount availability failures throw `NativeMountUnavailableException`.
- `ReentrantPoolExhaustedError` implements `Exception`.
- Missing mandatory FFI duration limits throw `ArgumentError`. Update catches that depend on the former superclass or exception type.
- `OsPolicy.sleep` takes a `SleepMode` and `OsPolicy.processTime` takes a
  `ProcessTimeMode` instead of strings. Null keeps upstream's defaults. Sleep
  caps and `uncappedSleep` keep their meanings.
- `ExposurePolicies` is a class with named, non-nullable policy fields.
  Replace policy record literals with `ExposurePolicies(...)`. Replace `'all'`
  with `const ExposurePolicy.allPublic()`, name collections with
  `ExposurePolicy.named(names)`, and null with
  `const ExposurePolicy.none()`. Omitted fields default to `none()`.
- `ExternalException` takes a `PythonException` and a named `attributes`
  argument. Replace string exception names with `PythonException` constants.
- `ExternalException.excType` is a `PythonException` field. Compare it with a
  constant, or read `.name` when code needs the upstream string.
- File operations use `FileContent`. Wrap strings with `TextFileContent` and byte buffers with `BytesFileContent`. Custom `AbstractFile` implementations and callback signatures must return and accept these types. Byte-buffer sharing remains unchanged.
- `MountDir` and `MountDir.fromSource` take a `MountMode`
  (`MountMode.readOnly`, `MountMode.readWrite` or `MountMode.overlay`)
  instead of a mode string. Mount permissions, defaults and wire spellings are
  unchanged.
- The host speaks protocol 7 and requires a minimum worker protocol of 7. Protocol 6 workers are refused. In-process bindings must report exactly 7.

### Added

- `CollectStreams.snapshotOutput()`, `CollectString.snapshotOutput()`,
  `ExternalModule.copyAttrs()` and `copyPublicAttrs()`,
  `FakeMontySession.snapshotFeeds()` and
  `FakeMontySession.snapshotAnswers()` name the copies their existing getters
  return.
- `PythonException` provides constants for Monty's builtin exception names.
  Its constructor is private. Custom Python exception types remain unsupported.
- `ModuleRegistration.module` wraps a direct module and
  `ModuleRegistration.factory` wraps a synchronous or asynchronous factory.
  The registration map remains live. Successful factory results remain cached
  per session. Failed factories remain retryable.
- Sandbox code can import `.py` modules and packages from mounted directories and the OS handler.

### Changed

- Use `decodeOutput()` for completion decoding, `toDart()` for Dart projection, and `toDuration()` for timedelta conversion. Existing upstream-named getters remain available. An unrepresentable timedelta throws `DurationConversionException` instead of `StateError`.
- The `dartValue` getters return `Object` for `MontyDict`, and return `ExternalModule`, `MontyEllipsis`, `MontyNotImplemented`, and `MontyTime` for the other narrowed types, respectively.
- Pools recycle each worker after 1,000 checkouts by default. An explicit null disables recycling. Pools refill toward `minProcesses` in the background after retirement or worker death, with exponential backoff from 100 ms up to 30 seconds after spawn failures or immediate idle deaths of refill workers.
- `typeCheckFormat` accepts `DiagnosticFormat`. Use `DiagnosticFormat.jsonLines` for either former JSON-lines spelling. Null still selects `full`.
- `MontySyntaxError.display` and `MontyRuntimeError.display` accept
  `ExceptionDisplayFormat`. `MontyStdTypeProxy.kind` uses `BuiltinKind`.
  Rendered error text, representations and encoded strings retain upstream
  spelling.
- The worker writes dump format version 15 and accepts versions 13 through 15, including version 14 dumps from the 0.140.0 package. Payload compatibility still determines whether a dump loads.
- `OSAccess(maxTotalFileBytes: ...)` defaults to the exported `maxTotalFileBytesDefault` constant of 50,000,000 bytes across `MemoryFile` content and refuses growth with `OSError` ENOSPC. Null removes the cap. A negative value throws `ArgumentError`.
- `OSAccess.files` excludes files removed by `unlink` or replaced by a rename. A file used as a directory in a path raises `NotADirectoryError`. `rmdir` on `/` raises `OSError` EBUSY. A file that holds bytes receives UTF-8 bytes from text appends without a decode of its stored content.
- An error or typing error with `feed_suspended = true` retains the feed's host state so the outstanding suspension remains resumable.
- The host routes `typing.get_type_hints` before mounts and the OS handler without inspecting annotations. Class-ID targets and callable host values return `{}`. Function-name targets resolved to `ClassType` or `ClassInstance` raise `NameError` for `Any` or `KW_ONLY`, respectively. Other resolved host values raise `TypeError`. A pending async module factory raises `RuntimeError`. Missing entries return `{}`.
- Pins upstream monty v1.5.0.

## 0.140.0

### Added

- `MontyDecimal` carries a Python `decimal.Decimal` across the wire as its exact text. It compares and hashes with `int`, `float`, `BigInt`, `bool` and `complex` values as Python does, and decimal exceptions and the `decimal.Decimal` type name reach Dart unchanged.
- `MontyValue.fromDart` converts `BigInt` to `MontyBigInt`, `Duration` to `MontyTimeDelta` (normalized as a Python `timedelta`, within its day range) and `Set` to `MontySet`.

### Changed

- When the package FFI library exists but fails to load, `MontyBackend.ffi` reports the loader error together with the `build_worker: true` and `workerLocation` guidance.
- Pins upstream monty 1.4.0.

### Fixed

- The build hook reports missing wasm hosts, identifies the archive that failed, and labels installed worker libraries correctly.
- `MontyBackend.ffi` loads the bundled worker library before the package fallback on desktop.
- `OSAccess` preserves files and directories on self-rename and rejects directory moves into descendants before mutation.
- `OSAccess` rejects seed files that conflict with inferred directories in either insertion order.

## 0.130.0

### Breaking

- `package:dart_monty/core.dart` is removed. Import `package:dart_monty/dart_monty.dart`, which exports the full API.
- `package:dart_monty/dart_monty.dart` contains the core API. Replace imports of `package:dart_monty_core/dart_monty_core.dart` and change the build-hook `user_defines` key from `dart_monty_core` to `dart_monty`.
- `OsPolicy.sleepSystemMax` accepts the exported `uncappedSleep` value for no cap. Null keeps the 10-second default, while `OSAccess(maxSleep: null)` keeps host sleeps uncapped.
- `RandomSeed.bytes` accepts `List<int>` instead of `Uint8List`.
- `OsPolicy.datetime` uses `DateTimePolicy`, replacing string modes and `fixedDatetime`.
- `OsPolicy.timezone` uses `TimeZonePolicy`, replacing string names and `fixedTimezone`.
- `OsPolicy.randomStart` uses `RandomStartPolicy`, replacing string modes and `randomSeed`.
- `TimeZone` is replaced by `MontyTimeZone(offsetSeconds: ..., name: ...)` in `OsPolicy.timezone`, wrapped in `TimeZonePolicy.fixed`.
- `FakeMontySession.willLookUp` becomes `willLookup`.
- `FakeMontySession.willCall` and `willCallOs` rename `eager:` to `allowEagerAwait:`.
- `FakeMontySession.willPrint(text, {stream})` becomes `willPrint(stream, text)`, with both positional and the stream first, as in `CollectStreams.call`.
- `MontyClassProxy.instanceId` becomes `id`.
- `MontyNamedTuple.values` and its constructor parameter become `items`.
- `MontyTime.microsecond` changes from required to optional, with a default of `0`.
- `ExternalModule` takes `Map<String, Object?>` instead of `Map<Object?, Object?>`.
- `MontyDateTime` accepts `fold`, defaulting to 0. The Dart wrapper retains it, and the upstream wire value omits it.
- `MontyDateTime.timezoneName` and `MontyTime.timezoneName` are renamed to `timeZoneName`.
- `MontyBytes.value` and `dartValue` are unmodifiable `Uint8List`s. Its constructor raises `ArgumentError` for integers outside 0..255, and `MontyValue.fromDart(bytes.dartValue)` produces bytes. `MontyBytes`, `MontyList`, `MontyTuple`, `MontyDict`, `MontySet`, `MontyFrozenSet` and `MontyNamedTuple` copy supplied collections into unmodifiable storage and use non-const constructors. Separately built equal values are distinct, so the arena writer encodes separate containers. `MontyClassProxy.attrs` and `MontyClassTypeProxy.attrs` retain their supplied mutable maps. `ExternalModule` copies its attributes into an unmodifiable internal map. Its `attrs` and `publicAttrs` getters return mutable copies. The attribute values remain shallow shared references.
- `ExternalModule.attrValue` is removed. Use `publicAttrs` for raw public attributes and `MontyValue.fromDart` for explicit value conversion, leaving nested ExternalModule values unchanged.
- `DirectorySnapshot` and `DirectorySource.snapshot()` become `DirectoryTree` and `DirectorySource.tree()`.
- `MountDir.hostPath` changes from `String` to `String?` and returns `null` for source mounts.
- `MontyFileHandle.binary`, `readable` and `writable` lose `@visibleForTesting` and support production callers.
- The `DirectoryTree` constructor's `files` and `directories` parameters default to `const {}`.
- `MemoryFile.content=` is replaced by `MemoryFile.writeContent`.
- `CallbackFile.read=` is removed. Supply the read callback at construction and keep mutable state in its closure when required.
- `CallbackFile.write=` is removed. Supply the write callback at construction and keep mutable state in its closure when required.
- `MontyHostFunction.parity` becomes the const unnamed `MontyHostFunction` constructor. Function, method and `OsHandler` callbacks accept `FutureOr<Object?>` results. Fields, properties and the `ClassType` constructor's `convertValue` callback accept nullable Dart values. All callback families share value conversion and Python refusals.
- `MontyTelemetry.startSpan` renames `parent` to `context`.
- The `ClassInstance` constructor's `policies` parameter is optional, with a default that exposes nothing.
- `MontyTelemetry.currentContext()` becomes the getter `currentContext`.
- `ClassType` places its named `id` parameter last instead of first.
- `parityCoroutine` is replaced by `coroutine<Object?>` with `MontyHostFunction` for Dart result conversion.
- Constructor-only configuration has no public readback. Retain the supplied arguments: `HostClass` (`instance`, `attributes`, `methods`, `construct`), `ClassType` (`policies`, `init`, `instancePolicies`), `ClassInstance` (`policies`) and `MountDir` (`writeBytesLimit`, `memoryUsageLimit`).
- `MontyHostFunction` and `ExternalModule` provide host integration. Replace `HostFunction`, `MontyExtension` and runtime extension registration with explicit host values passed through `externalLookup` or session modules.
- `TransportFeatureNotYetSupportedException.transport: String` becomes `backend: MontyBackend`.
- `SuspendedSnapshot` declares `resumeAuto()`, `dump()`, `position`, `scriptName` and `traceContext()` for callers that handle all suspension types.
- `Monty.withPool` and `Monty.withSession` accept callbacks returning `FutureOr<T>` instead of `Future<T>`.
- `FrameTooLargeException` is internal. Catch `MontyRuntimeError` for an oversized session request.
- `MontySessionChannelPid` and `channelPid` are removed. Use `MontySession.workerPid`.
- `MontySession` replaces `MontyRuntime`, `MontyBridge` and `WorkerSession` as the execution API. Use `Monty.withPool` and `Monty.withSession`, then call `feedRun` for a result or `feedStart` for resumable execution.
- `MontyPoolOptions`, `MontySessionOptions` and public `FeedOptions` are removed. Pass their fields as named parameters to `Monty.start`, `withPool`, `checkout`, `withSession`, `MontySession.feedRun` and `feedStart`.
- `MontySession` requires explicit replacement after a fatal failure. Close the failed session and check out a new session from `Monty`.
- `MontyValue.dartValue` and public value patterns provide value projection. Replace private projection helpers with these APIs.
- `MontyBackend` gains `ffiWasm` and `Isolation` gains `wasm`, so an exhaustive `switch` over either enum needs a new case.

### Added

- `Monty.start` and `Monty.withPool` accept `backend` to select `MontyBackend.process`, `MontyBackend.ffi` or the platform default.
- `MountDir.fromSource`, `DirectorySource` and `MemoryFile` provide in-memory filesystem mounts on process, browser worker and FFI transports.
- `MontySession.closeBounded` returns an `InterpreterCloseReceipt` within a caller-supplied deadline. `safeCleanup` signals safe host cleanup and `resourceRelease` signals confirmed interpreter release.
- `Monty.release` refuses new checkouts and waits for all owned workers, including pending starts. `Monty.resourceRelease` exposes that completion.
- `runWithSessionTelemetry` attributes `MontyTelemetry` records to a logical session and isolates recorder drain from sibling sessions.
- `MontyBackend.ffiWasm` runs each interpreter as a wasm module inside Wasmtime on a native thread of the host process, with preemptive cancellation and a hard memory ceiling. Its pools report `Isolation.wasm`. The wasm host library comes from the build hook when the root package sets `build_wasm_host: true` under `hooks.user_defines.dart_monty`, or from the path in `DMW_HOST_LIBRARY`.
- `MontyBackend.ffi` runs on iOS. With `build_worker: true` under `hooks.user_defines.dart_monty`, the build hook compiles the worker library for the iOS device or simulator target and bundles it as a code asset, and the backend loads that asset in-process with `Isolation.none`. The worker builds from `native/worker`, which the pub.dev archive omits, so iOS apps depend on the repository through git or a path.

### Changed

- `dart_monty.dart` exports `PrintCallback` and `SuspendedSnapshot`. `dart_monty_testing.dart` exports `FakeAnswer` and the types in its session signatures: `DirectoryTree`, `DirectorySource`, `ExternalResult`, `InterpreterCloseReceipt`, `MontySession`, `MontySnapshot`, `MontyValue`, `MountDir`, `OsHandler` and `PrintCallback`. `unsafe_callback_file.dart` exports `AbstractFile`.
- `MontySession` runs Python with upstream monty 1.3.0 on desktop, server, Chrome and Firefox, iOS with in-process FFI, and Safari under dart2js.
- Python's `functools` provides `lru_cache` and `cache`. The type of a cached function reaches the host as the builtin type proxy named `functools._lru_cache_wrapper`.
- A type-checked feed beyond the parser's nesting limit is rejected with the syntax error `Source is too deeply nested`.
- Host calls can suspend inside a user `__iter__` reached by `iter()`, a user `__next__` reached by `next(it, default)`, a `functools.reduce()` callback and a `functools.lru_cache` miss.
- A host call from a `for` loop over a user `__next__` or a `sorted(key=)` callback raises `NotImplementedError` when it tries to suspend. The message is `external function '<name>' cannot suspend in this synchronous context`, or `OS function '<name>' cannot suspend in this synchronous context` for an OS call.
- The upstream compatibility corpus contains 703 cases.
- A session dump can only tighten the loader's resource limits. Feed and turn duration limits remain in force after restore. A dump cannot downgrade these ceilings or its format version. An incompatible format is rejected with a message such as `dump format version 12 is older than 13`.
- `MontySession` keeps Dart host callbacks in the caller's isolate while Python runs in a process, browser worker or native interpreter thread.
- `ResourceLimits` controls FFI execution duration without an implicit 30-second session-host limit.
- `Monty.start` takes `checkoutTimeout` as an optional argument, like `Monty.withPool`. Null, the default, waits forever for a free worker.
- `dart_monty` requires `hooks` ^2.2.0 and `code_assets` ^2.2.0. Packages that need `hooks` 2, such as `sqlite3` 3.6 and later, can depend on `dart_monty`.

### Fixed

- `Monty` retains a crashed worker's capacity reservation until the transport confirms release, preventing replacement workers from exceeding pool limits.
- `MontySession.safeCleanup` makes host resources eligible for cleanup only after session telemetry drains.
- `MountDir.fromSource` reports the FFI backend in `TransportFeatureNotYetSupportedException` for unsupported mixed mounts.
- `MontyValue.fromDart` converts repeated equal strings and repeated `NaN` in linear time. Equal strings that are not identical, on the VM, and `NaN`, under dart2js, each convert to one shared value.
- `MontySession.close` cancels a queued FFI turn. The pool shuts down an FFI worker by waiting for its native thread to release, and kills the worker when that wait times out.
- An iOS build under Xcode compiles the worker's host build scripts with `/usr/bin/cc` and `/usr/bin/c++` so host dependencies resolve the macOS SDK.
- On iOS, `MontyBackend.ffiWasm` honours a `DMW_HOST_LIBRARY` set as a launch environment variable. The lookup falls back to C `getenv`, because `Platform.environment` does not contain launch variables there.
- A macOS build under Xcode compiles the worker with `/usr/bin/cc` and `/usr/bin/c++` so worker builds resolve the macOS SDK.
- Native mount overlays account for their buffers outside an FFI session's memory limit. Overlay writes avoid false `MemoryError` failures in the in-process interpreter.
- A host callback that checks out a session from its own pool while every worker is held throws `ReentrantPoolExhaustedError` at once.
- On Windows, `MountDir.hostPath` reports the host directory without the `\\?\` extended-length prefix. An extended UNC path is reported as `\\server\share\...`.
- On Windows, a process worker has one second to exit after a fatal error before it is killed, so a worker that exits on its own reports its exit code. Other platforms keep 100 ms.

### Removed

- `SandboxExtension`, `EventLoopExtension` and workspace policy leave the core package. Compose application policy over `MontySession` explicitly.
- `WorkerSession` and the session host are removed along with packaged off-page Dart hosting, forced dart2wasm callback semantics, application registry generation or validation, caller/split RPC, or heartbeat watchdogs.
- `TelemetryHub` is removed. Install a `MontyTelemetry` adapter with `instrumentTelemetry` for application routing.

## 0.120.1 - 2026-10-30

- Require dart_monty_core 0.120.1, which fixes the Windows build hook when
  the hooks runner filters `LOCALAPPDATA` from its environment.
- Fix `example/web/run.sh` and the Pages/ladder tooling on Windows: the
  dart_monty_core root read from `package_config.json` came out as `/C:/...`,
  so `run.sh` stopped with "could not locate dart_monty_core assets". The four
  scripts now share `tool/core_root.py`, which converts the root with
  `url2pathname` and resolves it against the config file, so a relative
  (path-dependency) `rootUri` resolves correctly too. Its tests run in the gate
  and in a new `windows-2025` CI job.

## 0.120.0 - 2026-10-29

- Overhaul the runtime Pages site with shared navigation/theme, resolved build
  metadata and an exact-output example catalog. Add workspace ownership,
  explicit child module grants, tools, stdlib, VFS scans and structured errors.
  Build and smoke branch artifacts; publish only tested main artifacts.

- Depend on dart_monty_core 0.120.0 from pub.dev (upstream monty 1.2.0).
  Native targets use core's prebuilt worker downloaded from its GitHub release;
  browsers use core's committed assets. The facade
  exports `ExternalModule`, runtime root sessions accept `externalModules`,
  and sandbox children use only `childExternalModules`. Integration tests
  pin rename's target-path result, shared file iteration position, and cwd
  retention after type-check rejection.

## 0.110.0-dev.4 - 2026-10-20

### Added

- The facade exports `OSAccess`, `MontyBool`, `MontyInt`, `MontyFloat`,
  `MontyString`, `MontyList`, `MontyTuple`, `MontyDict`, and `MontyBytes` so a
  host function can be written from the dm import alone. The facade has 54
  names.
- The facade exports `Frame`, `MontyRuntimeError`, `MontySyntaxError`,
  `MontyTypingError`, `MontyCrashedError`, `MontyExceptionValue` and
  `FrameTooLargeException`, so a consumer can read traceback frames and the
  error subtype from the dm import alone. The facade has 61 names.
- `BridgeRunError` gains `displayMessage`, `cause`, `causeStack` and
  `throwCause()`. `cause` is the `MontyError` for a Python failure or the
  recorded throw for an infrastructure failure, and `throwCause()` rethrows it
  with the captured stack. `message` is unchanged.
- `HostFunction.parity` registers a host function whose arguments and result
  follow pydantic-monty 1.1.0. Its handler may return any Dart object: `null`
  becomes `None`, and an object with no Monty form raises Python `TypeError`
  (`Cannot convert <type> to Monty value — wrap class instances in
  pydantic_monty.ClassInstance(...)`). A call that its parameters cannot bind
  raises Python `TypeError` with the CPython message. The original
  `HostFunction` constructor is unchanged.
- `docs/reference/upstream-divergences.md` lists every known behaviour that
  differs from pydantic-monty 1.1.0. It adds rows D-1 to D-3 to core's
  C-1 to C-12.

### Changed

- dart_monty builds on dart_monty_core 0.110.0-dev.4.
- dart_monty and dart_monty_core are 0.110.0-dev.3. VM tests and native
  programs use the prebuilt worker that core's build hook installs from the
  core release, and CI uses that worker without building one.

### Fixed

- The installation page lists the Git tag for `dart_monty`, the root
  `dependency_overrides` entry for `dart_monty_core`, and the worker build
  opt-in that native programs need. The user docs, tutorials and architecture
  pages use the current API.

### Breaking

dart_monty now builds on dart_monty_core 0.110 (the worker API). This first
step ports the types; behaviour that core no longer provides is rebuilt by the
following D1 changes, and until then it throws `UnimplementedError` naming the
change that brings it back.

- **`dart_monty_testing.dart`** and **`monty_backend_spi.dart`** are gone.
  Tests script `FakeMontySession` from `dart_monty_core_testing.dart`.
- **`DartMonty.ensureInitialized`** is gone: the web needs no init call. The
  `web` dependency goes with it.
- **`PlatformBridge`** is gone. `MontyBridge({required MontySession session,
  BridgeLogger? logger})` replaces `MontyBridge(platform:, limits:)`.
- **`MontyRuntime(...)`** is now **`await MontyRuntime.start(...)`**;
  `MontyRuntime.defaultCheckoutTimeout` is 30 s.
  `clearState()` returns a `Future`.
- **`ExtensionCoordinator.generateSystemPrompt`**, `systemPromptPrefix` and
  the `sandbox_spawn(system_prompt=)` parameter are gone;
  `MontyExtension.systemPromptContext` stays.
- **`SandboxExtension`** no longer takes `platformFactory`; `childLimits` is a
  `ResourceLimits`.
- OS handlers are core's **`OsHandler`** (`MontyValue` arguments and result)
  instead of `OsCallHandler`, and raise `ExternalException(excType, message)`
  instead of `OsCallException`. `HostFunctionSchema.mapAndValidate` takes
  `(args, kwargs)`.
- **`timeHandler`** is gone, with the `date.*` and `datetime.*` routing in
  `defaultOsHandler()`: the worker answers the clock with upstream's `system`
  clock (UTC), so clock calls never reach a handler. `composeOsHandlers`,
  `osArgString` and `PathOp` are no longer exported.
- **OS-call declines are synchronous.** `fsHandler`, `memoryFsHandler`,
  `sandboxedFsHandler`, `readOnlyHandler`, `overlayFsHandler` and the composer
  decline with `throw const OsCallNotHandledException()` and answer
  synchronously; a returned `Future` that fails with it no longer declines
  (core raises `TypeError`). `envHandler` declines an unknown `os.*` operation
  instead of throwing `UnsupportedError`.
- **`ExecutionHandle.result`** and `HostContext.subExecute` complete with a
  `MontyValue` and fail with `MontyError`; `BridgeRunError.exception` and
  `ChildFailed.exception` are `MontyError`.
- **`BridgeLogger.silent`** is the silent logger.
- **`MontyBridge.execute`** runs each execution as one `feedRun` on the
  session. Print text is collected with core's `CollectString` and attached
  to the run's terminal event. With no OS handler registered, OS calls take
  the worker's default (`PermissionError` for a filesystem call,
  `RuntimeError` for any other) instead of dm's `PermissionError`, and emit
  no events. A declined call reports `BridgeOsCallResult.result`
  `'Declined'`. Calls the worker answers itself (the OS policy's clock and
  sleep, mounts) emit no events.
- A run that fails with a throw that is not a `MontyError` emits
  `BridgeRunError(exception: null)`, and `extractBridgeResult` rethrows the
  original throw.
- Host functions are passed to the feed as core `MontyHostFunction` values.
  A `DispatchMode.future` function is a core `coroutine`; a
  `DispatchMode.sync` one is awaited and Python sees its value. A call to an
  unregistered name, or to a function with no handler on this backend, now
  raises `NameError` instead of `RuntimeError: Unknown function`. Validation
  and handler failures still raise `RuntimeError`; a handler that throws an
  `ExternalException` raises that exception's type.
- **`MontyRuntime.start(pool:)`** runs on a core `Monty` pool. With a `pool`
  the caller sizes and closes it; without one the runtime starts its own,
  with room for a root execution, a sub-execution and a `SandboxExtension`'s
  `maxChildren`, and closes it on `dispose`. That default pool finds the
  worker by core's discovery; until the worker ships with core, pass a pool
  started with `workerLocation`. Shared mode holds one session for the
  runtime's life; sandbox mode checks one out per `execute` and closes it.
  `execute(inputs:)` binds globals through the feed instead of a code prefix,
  and `execute(os:)` is that feed's OS handler.
- **`ExecutionHandle.cancel`** closes the execution's busy session: a running
  turn fails with `MontyCrashedError`, a pending host call fails at once. In
  shared mode the next `execute` runs on a fresh session, without the old
  globals. Cancel also cancels the `HostContext.cancelToken` of the
  execution's host calls; after the execution ends it does nothing.
- **`clearState()`** disposes the extensions, closes the held session and
  checks out a new one. **`dispose()`** releases the session and an owned
  pool even when an extension's `onDispose` throws, then rethrows.
- `MontyRuntimeRef` and `currentBackendKind` are no longer exported.
- **`HostContext.subExecute`** runs on a second session checked out of the
  runtime's pool, with default limits, the inputs bound by the feed, no OS
  handler and no host functions; the session is closed afterwards, and on
  `dispose`. A checkout that waits past the pool's `checkoutTimeout` fails
  with `TimeoutException`. A bridge built on a bare session gives handlers
  no `subExecute`, so `run_script` raises its `StateError` there.
  `run_script` returns the sub-script's value as it is (a tuple stays a
  tuple).
- **`HostFunction.childPropagation`** and `ChildPropagation` are gone: a
  function registered on a runtime never reaches a child sandbox.
  `HostFunctionSchema.mapAndValidate` and the `HostArgs` extension are no
  longer exported.
- **`MontyExtension.coordinator`** and **`MontyRuntime.coordinator`** are
  gone, and `ExtensionCoordinator`, `StructLogBridgeLogger`,
  `NullBridgeLogger` and `UnsupportedBackendError` are no longer exported.
  Use `BridgeLogger.silent` to silence logging; a `null` logger is still
  dm's struct_log logger. An unsupported backend still fails attachment
  with an `Error`.
- **`EventLoopExtension`** no longer exposes `channelState` or
  `channelStateSignal`, and `EventLoopState` and its variants are no longer
  exported; use `isWaiting`.

- **`MontyRuntime.start(limits:)`** sets the `ResourceLimits` of the
  sessions `execute()` runs on: the held session (and each one that replaces
  it) in shared mode, each execution's session in sandbox mode.
  Sub-executions keep the defaults.
- In shared mode a feed that fails with **`MontyCrashedError`**, or with a
  `MemoryError` or `TimeoutError` (what a memory or time limit raises),
  closes the held session, and the next `execute()` runs on a fresh one with
  empty globals. The extensions stay attached; it is not a `clearState()`.
- **`MontyValueX`** is no longer exported. Read values with `dartValue` or a
  pattern on core's `MontyValue` subtypes.
- **The only library entry point is `package:dart_monty/dart_monty.dart`.**
  The former `dart_monty_bridge.dart` entry point is gone. Core types are
  re-exported only for these nine names: `Monty`, `MontySession`,
  `MontyValue`, `MontyNone`, `MontyError`, `ResourceLimits`, `OsHandler`,
  `OsCallNotHandledException` and `ExternalException`. Import any other core
  type from `package:dart_monty_core/dart_monty_core.dart`.
  `extractBridgeResult` is no longer exported.
- The message bus moved to the extras package. No compatibility alias and no
  extras dependency is added to dart_monty.
- A host function returns a dataclass-like value as core's `ClassInstance`;
  `example/dataclass_demo.dart` shows it.

Eight features that nothing used have been moved out of this package. There
is no deprecation period and no replacement API.

- **`JinjaTemplateExtension`** (`tmpl_render`) and
  `defaultMaxTemplateInputSize` are gone, and with them the `dinja`
  dependency.
- **`defaultExtensions()`** is gone. List the extensions you want explicitly,
  e.g. `[MessageBusExtension(), EventLoopExtension()]`.
- **`StatefulExtension`** and **`HasStateSignal`** are gone, as is
  `ExtensionCoordinator.statefulObservations()`. `EventLoopExtension` and
  `SandboxExtension` keeps `childrenSignal`; they no
  longer expose `state`, `stateSignal`, `stateSignalAsObject` or
  `setInitialState`.
- **`MontyInterceptor`** is gone: the `interceptor` parameter of
  `MontyRuntime`, `MontyBridge` and `PlatformBridge` is removed, and so is
  `HostFunction.isInfra`, which only selected functions that skipped the
  interceptor. Host functions are always called directly.
- **`DescriptionProvider`** is gone, with the `descriptionProvider` parameter
  of `MontyRuntime` and `ExtensionCoordinator.attachTo`. Put the description
  in the function's `HostFunctionSchema`.
- **`FunctionSurface`** is gone, with `HostFunction.surfaces` and
  `exposedSchemas` on `MontyRuntime`, `MontyBridge` and `PlatformBridge`. Use
  `schemas`.
- **`ParamRenderHint`** is gone, with `HostParam.renderAs` and
  `HostParam.renderHintFrom`. `HostParam.toJsonSchema()` no longer emits
  `x-render-as` or `x-render-hint-from`.
- **`ChildSystemPromptBuilder`** is gone, with
  `SandboxExtension.systemPromptBuilder`. A child's system prompt is now only
  the `system_prompt` argument of `sandbox_spawn`.

The published web demos no longer show template rendering.

### Changed

- The package version is `0.110.0-dev.2`, matching `dart_monty_core`. The
  `dart_monty_core` constraint is `^0.110.0-dev.2`, resolved from the commit
  behind that core's `v0.110.0-dev.2` tag, and every published demo page shows
  both.

### Fixed

- Extensions of equal `priority` attach in registration order even when more
  than 32 are registered, where `List.sort` is not stable.
- A child spawn that fails part-way (a `createChildInstance` throws) disposes
  the clones it already made instead of leaking them.

- `timeHandler`: `datetime.now()` and `datetime.now(tz)` dropped the
  milliseconds. Python's `datetime.microsecond` is the whole sub-second part,
  but the handler copied Dart's `DateTime.microsecond`, which holds only the
  part below one millisecond, so 12:34:56.123456 reached Python as `.000456`.

## 0.23.0

Requires `dart_monty_core` 0.23 (monty v0.0.23), consumed from the `v0.23.0`
git tag. That release is tagged but not on pub.dev, so the pin stays a git ref
and this package is not publishable until it is.

The version jumps 0.18.0 -> 0.23.0 rather than 0.19.0 so that dart_monty and
dart_monty_core state the same number. They are released together and pinned to
each other; two different numbers on one line made "which core does this
dart_monty want" a question you had to open `pubspec.yaml` to answer, and the
published page said `v0.18.0 - dart_monty_core integration/0.23`, which reads
like a mismatch rather than a pairing.

### Changed

- `dart_monty_core` is pinned to the `v0.23.0` tag in `pubspec.yaml`,
  `example/pubspec.yaml`, `example/web/pubspec.yaml` and `pages.yaml`;
  `tool/check_core_ref.sh` requires all four to agree. It was an
  `integration/0.23` branch ref until that line was merged and tagged.

### Fixed

- The example smoke test ran its children from the repo root, where each one
  republished the native asset this process had mmap'd, killing the test runner
  with SIGBUS/SIGSEGV/SIGABRT. They now run inside `example/`
  (dart_monty_core#161, dart-lang/sdk#62361).
- `el_recv()` is an async host function, so monty returns a coroutine from it.
  The event-loop and signals experiment scripts called it bare and failed with
  `TypeError: 'coroutine' object is not subscriptable`; they now `await` it.

### CI

- `ci.yaml` and `pages.yaml` fire on `integration/**`, not `main` alone. Six
  commits had previously run TruffleHog and nothing else.
- New `test-integration` job runs the 26 integration-tagged files -- including
  13 of the 14 that exercise real `dart_monty_core` through FFI -- which no
  pipeline ran before (#452).
- DCM runs on the host; the container skips it visibly rather than failing on a
  version mismatch it cannot resolve.

## 0.18.0

Requires `dart_monty_core` 0.18.1 (monty v0.0.18).

### Breaking

- **`OsCallException` is now `dart_monty_core`'s.** The parallel
  `OsCallException(operation, message)` plus `OsCallFileNotFoundError` /
  `OsCallPermissionError` subclasses are gone. Handlers throw
  `OsCallException(message, pythonExceptionType: 'FileNotFoundError')` instead,
  and that type is delivered to Python — so `except FileNotFoundError:` /
  `except PermissionError:` now work (previously every OS error surfaced as
  `RuntimeError`). Catch sites that matched the old subclasses should switch to
  `OsCallException` and check `pythonExceptionType`.

### Added

- **`open()` / file I/O.** The filesystem handlers (`fsHandler`,
  `memoryFsHandler`, `sandboxedFsHandler`, and the read-only/overlay
  decorators) service Python's `open()` — read/write/append, binary mode, and
  `with open(...) as f:`. The bare `Open` OS-call routes to whatever handler
  backs `Path.*`; core's `resolveOpenCall` owns the open() semantics, so the
  handlers just supply their filesystem primitives. `read_bytes` now returns
  typed bytes so binary reads buffer correctly. See `example/file_io_demo.dart`.

## 0.17.1

Requires `dart_monty_core` 0.17.1 — see its changelog for `MontyCallback`,
`.args`, and `inputs:` details.

### Breaking

- **`MontyRuntime(useFutures: true)` removed.** Set `dispatch: DispatchMode.future`
  on each `HostFunction` that Python should be able to `await` instead.
- **`MontyCallback`/`.args` rename** — inherited from `dart_monty_core` 0.17.1;
  update all handler signatures and `MontyPending`/`MontyOsCall` field accesses.

### Added

- **`DispatchMode.future`** on `HostFunction` — makes a handler `await`-able from
  Python; `asyncio.gather` over multiple such functions runs them concurrently.
- **`execute(inputs:)`** — inject Dart values as Python variables for one call.
- **`buildRunScriptFunction`** — `HostFunction` factory that runs a named Python
  script.
- **`HostContext.parent` / `subExecute`** — safe sub-execution from inside a
  handler; direct `runtime.execute()` re-entrancy is guarded.

## 0.17.0

- Low-level bindings have been factored into a separate package,
  [`dart_monty_core`](https://pub.dev/packages/dart_monty_core).

## 0.13.0

### Breaking

- **`MontyResult.value` is now `MontyValue?`** (was `Object?`). Use pattern
  matching or `.dartValue` for migration:
  ```dart
  switch (result.value) {
    case MontyInt(:final value): print(value);
    case MontyString(:final value): print(value);
    case MontyDate(:final year, :final month, :final day): ...
  }
  ```
- **`MontyPending.arguments` is now `List<MontyValue>`** (was `List<Object?>`).
  Same for `kwargs` (`Map<String, MontyValue>?`).
- **`MontyOsCall.arguments/kwargs`** follow the same typed pattern.
- **Removed cancel infrastructure**: `MontyCancelledError`,
  `MontyCancelToken`, `MontyCancelRegistry`, `cancel()`, `handleId`,
  `sandbox_cancel` host function — all removed. Upstream `LimitedTracker`
  with `time_limit_ms` provides runaway protection.

### Added

- **`MontyValue` sealed class** with 18 subclasses for type-safe Python
  values: `MontyNull`, `MontyBool`, `MontyInt`, `MontyFloat`, `MontyString`,
  `MontyBytes`, `MontyList`, `MontyTuple`, `MontyDict`, `MontySet`,
  `MontyFrozenSet`, `MontyDate`, `MontyDateTime`, `MontyTimeDelta`,
  `MontyTimeZone`, `MontyPath`, `MontyNamedTuple`, `MontyDataclass`.
- **`__type` JSON wrappers** in Rust `convert.rs` for lossless round-trips
  of all `MontyObject` variants (Date, DateTime, Path, Tuple, Set, etc.).
- **OsCall support**: Python code using `pathlib`, `os.getenv`, `os.environ`,
  `date.today()`, `datetime.now()` now yields to Dart instead of erroring.
  New `MontyOsCall` sealed subclass, `OsCallHandler` callback, and
  `BridgeOsCallStart`/`BridgeOsCallResult` events.
- **Platform-aware `OsCallHandler`** via conditional imports: `dart:io` on
  native (full filesystem + env + datetime), datetime-only on web.
- **Tier 20 ladder fixtures** for OsCall operations (12 tests, cross-platform).

### Changed

- **Upgrade Monty interpreter from 0.0.9 to 0.0.10** (via `runyaga/0.0.10` fork branch)
- Cherry-picked upstream JSON perf improvements and mount edge case fixes
- Fork reduced to 1 meaningful commit (`frames.is_empty()` guard fix)
- `HandleState` simplified: 6 clean variants (Ready, Paused, OsCall,
  Futures, Complete, Consumed), no tracker-type doubling

### Fixed

- Lossless JSON round-trips for datetime types (were opaque debug strings)
- Ladder fixture expected values updated for `__type` wrappers
- Gate compliance across all packages (format, analyze, test)

## 0.12.0

### Changed

- **Upgrade Monty interpreter from 0.0.9 to 0.0.10** (via `runyaga/0.0.10` fork branch)
- Upstream monty 0.0.10 adds: mounting filesystems, async in Rust,
  executor deduplication, multi-module import statements (`import a, b, c`),
  JSON performance improvements, CI improvements (zizmor, yamlfmt, PGO fixes)
- Update snapshot format pinning for v0.0.10 postcard changes
- Bump `NATIVE_LIB_VERSION` to 0.10.0

### Fixed

- **Cancel race condition**: `cancel()` was a silent no-op when called before
  the worker isolate sent back its handle ID (during Rust compilation). Now
  awaits the handle ID with a 10s timeout instead of dropping the cancel.
  Reliably reproducible on cold-start cancel at <150ms delay.
- Fix analyzer infos in FFI mock test (`curly_braces_in_flow_control_structures`,
  `document_ignores`)
- Apply `dart format` (tall style) across all packages

## 0.11.0

### Breaking

- **API audit**: Trim public barrels across all packages. Internal
  implementation types moved to SPI barrels (`ffi_backend_spi.dart`,
  `wasm_backend_spi.dart`, `bridge_internals.dart`). Remove deprecated
  `MontyCancelledException` typedef and `BaseMontyPlatform` static methods.
  Remove `JsonExtension` from bridge barrel.

### Changed

- **Upgrade Monty interpreter from 0.0.8 to 0.0.9** (via `runyaga/0.0.9` fork branch)
- Upstream monty 0.0.9 adds: `json` module, `datetime` module, nested subscript
  assignment, `max()` kwargs/default, `str.expandtabs()`, BigInt string conversion
  limit, memory growth tracking
- Handle new `MontyObject` datetime variants (`Date`, `DateTime`, `TimeDelta`,
  `TimeZone`) in FFI `convert.rs` — serialized as debug strings for now

### Added

- **Tier 17: `json` module** (13 tests) — `json.dumps`, `json.loads`, roundtrip
  nested structures, `indent`/`sort_keys`/`separators` kwargs, None/bool
  serialization, number types, invalid JSON error handling
- **Tier 18: `datetime` module** (13 tests) — `date`, `datetime`, `timedelta`
  constructors, properties (`.year`, `.month`, `.day`, `.hour`, etc.), methods
  (`.isoformat()`, `.date()`, `.total_seconds()`), date arithmetic
  (`date - date`, `date + timedelta`), comparisons, both import styles
- **`docs/prompt.txt`** — recommended system prompt for LLMs generating Python
  code targeting the Monty sandbox
- Document upstream Monty module system in CLAUDE.md (`crates/monty/src/modules/`)

### Fixed

- Un-xfail tier 7 test #66 (`nested subscript assignment`) — now passes with
  monty 0.0.9
- **Native ladder gate was silently passing** — `tool/test_python_ladder.sh`
  ran `dart test --tags=ladder` without `--run-skipped`, so all ladder tests
  were skipped by `dart_test.yaml` and the gate reported PASSED without
  actually running them
- Remove obsolete `DYLD_LIBRARY_PATH`/`LD_LIBRARY_PATH` from gate scripts
  and test doc comments — the `hook/build.dart` native assets hook handles
  library resolution automatically for both `dart run` and `dart test`
- Fix `dart_test.yaml` skip messages in `dart_monty_ffi` and `dart_monty_bridge`
  to show correct invocation (`dart test --run-skipped --tags=...`)
- Add `--run-skipped` to `test_python_ladder.sh`, `test_snapshot_portability.sh`

### Docs

- Update README: add `json` module usage example, correct stdlib module
  coverage to "Partial" (only `math`, `re`, `json` — not all stdlib)
- Add Testing section to CLAUDE.md with `dart test` guidance

## 0.10.0

### Changed

- Upgrade Monty interpreter from 0.0.7 to 0.0.8 (via `dart_monty_native` 0.8.0)
- Upstream monty 0.0.8 adds: full `math` module, PEP 448 unpacking, `re` module,
  dict view/set operators, compiler stack-depth fixes

### Added

- **Tier 10: `math` module** (15 tests) — `factorial`, `sqrt`, `pi`, `e`, `ceil`,
  `floor`, `gcd`, `pow`, `log`, `isnan`/`isinf`, `fabs`, `copysign`, `sin`/`cos`,
  `radians`/`degrees`, combined hypotenuse
- **Tier 11: `re` module** (10 tests) — `match`, `search`, `findall`, `sub`, `split`,
  no-match `None`, capture groups, `sub` with count limit, multi-group `findall`
- **Tier 12: monty 0.0.8 features** (16 tests) — `filter()` builtin, PEP 448
  generalized unpacking (list, dict, function call, `**kwargs` call), augmented
  subscript assignment (list, dict), tuple/string comparison operators, `dict(zip(…))`,
  `dict(**kwargs)`, set operators (`|`, `&`, `-`), `getattr` (xfail: no classes)
- Un-xfail tier 7 test #65 (`import math`) — now passes with monty 0.0.8
- Register new tiers in web spike, WASM package, and site demo ladder runners

### Fixed

- ForIter stack corruption (#225) in nested for-loops with try/except — fixed by
  upstream compiler stack-depth tracking (#246, #268)

## 0.9.2

- Align all dependency lower bounds with actual API usage (fixes pub.dev
  downgrade tests across ffi, wasm, native, web)
- Update `dart_monty_ffi` constraint to `^0.8.3`
- Update `dart_monty_wasm` constraint to `^0.8.4`

## 0.9.1

> **Pre-1.0 stability notice**: dart_monty is under active development. APIs may
> change between minor versions. If you encounter issues, please
> [open an issue](https://github.com/runyaga/dart_monty/issues).

- Fix pub.dev analysis failure: update `dart_monty_ffi` constraint to `^0.8.2`
  (0.8.1 had a required `bindings` parameter incompatible with zero-arg `MontyFfi()`)
- Update `dart_monty_wasm` constraint to `^0.8.3`
- Update `dart_monty_platform_interface` constraint to `^0.8.0`

## 0.9.0

- **Pure Dart** — remove Flutter SDK dependency; all packages are pure Dart with compile-time conditional imports
- **`Monty()` convenience class** — auto-selects native (FFI) or web (WASM) backend via `dart.library.ffi` / `dart.library.js_interop`
- **Zero-arg constructors** — `MontyFfi()`, `MontyNative()`, `MontyWasm()` now default to production bindings
- **`Monty.withPlatform()`** — explicit backend injection for testing or custom bindings
- **Fix**: WASM bindings use static method API matching JS bridge (was broken since Worker pool refactor)
- SDK constraint raised to `^3.10.0`

## 0.8.1

- Fix CI release workflow: add WASM build step, remove broken AOT compilation
- Align all package versions and dependency constraints for clean pub.dev release
- Add `dart_monty_bridge` publish workflow
- Update release documentation in CLAUDE.md and CONTRIBUTING.md

## 0.8.0

- **WASM direct C-ABI** — bypass NAPI-RS entirely: 28 direct Rust function calls via `wasm32-wasip1`, drops SharedArrayBuffer/COOP/COEP requirement, WASM binary 4.5 MB (was 256 MB overhead)
- **CI** — lower patch coverage gate to 70% (issue #135 tracks raising to 95%)

## 0.7.0

- **CancellableTracker** — sealed `MontyError` hierarchy (6 subtypes), `MontyCancelToken` for cross-isolate cancel, FFI cancel via atomic flag in Monty bytecode loop
- **WASM multi-session** — Worker pool with `createSession`/`disposeSession`, timeout caching, binary snapshot transfer, strip NAPI-RS overhead (256MB → 16MB per session)
- **Monty fork migration** — switch from `pydantic/monty` to `runyaga/monty` fork with NameLookup handled internally in Rust
- **P0 safety fixes** — TOCTOU race in handle lifecycle, handle leak on error paths, sync throw deadlock in iterative execution
- **dispose() hang fix** — `dispose()` now calls `cancel()` first to unblock stuck FFI calls (#113)
- **Web ladder runner** — Dart-side `DartMontyBridge` construction, `getDefaultSessionId` API
- **Cancel experiment suite** — 9 experiments across JIT/AOT/WASM, all passing (evidence in `docs/cancel-experiments-evidence.md`)

## 0.6.2

- **dart_monty_bridge** (0.2.1): Add `printOutput` to `BridgeRunError`, `sandbox_free` host function, fix `cancel()` resource leak.

## 0.6.1

- **dart_monty_wasm**: Fix `toSerializable()` in worker bridge for robust dict/set/bigint handling
  - Add circular reference guard (WeakSet) to prevent stack overflow
  - Add cross-realm Map/Set duck-typing via `.get` presence/absence
  - Convert Set → Array (Python frozenset/set from NAPI-RS)
  - Convert BigInt → Number/String (prevents JSON.stringify crash)
  - Convert TypedArray → Array (Python bytes from NAPI-RS)
- Update all package READMEs with usage examples and human/AI attribution
- Enrich `example/example.dart` across all packages
- Add README and example doctest coverage (20 integration tests)
- Remove 8 obsolete planning docs

## 0.6.0

- **BREAKING**: Rename `dart_monty_desktop` to `dart_monty_native`
- **BREAKING**: Collapse `DartMontyWeb` to registration-only shim
- **BREAKING**: Add `BaseMontyPlatform` + `MontyCoreBindings` architecture
- Add `MontySession` API for state persistence (`run()`, `start()`, `resume()`)
- Add `MontyStateMixin` for shared state management across platforms
- Add capability interfaces (`MontyFutureCapable`, `MontySnapshotCapable`)
- Extract shared contract test harness (`LadderRunner`, `LadderAssertions`)
- Fix `restore()` to set restored instance to active state

## 0.4.3

- Fix vendored macOS dylib `install_name` pointing to CI runner path instead of `@rpath` (#47)
- Add `build.rs` to set `@rpath` install_name at compile time on macOS
- Add `install_name_tool` safety net in release CI workflow

## 0.4.2

- Plumb async/futures API through desktop Isolate bridge (`resumeAsFuture()`, `resolveFutures()`, `resolveFuturesWithErrors()`)
- Override async/futures methods in web extension with `UnsupportedError`
- Add tier 4 function parameter fixtures (keyword-only, mixed args/kwargs, forwarding, positional-only)
- Enable tier 13 async ladder fixtures (remove xfail)
- Add "Async gather" and "Function params" examples to desktop and web example apps
- Expand web ladder runner to tiers 1-9, 13, 15

## 0.4.1

- Extract reusable publish workflow for all 6 packages
- Add path filters to skip CI on docs-only changes
- Extract enforce-coverage composite action (DRY)

## 0.4.0

- Add `MontyResolveFutures` progress variant for async/futures support (M13)
- Add `resumeAsFuture()`, `resolveFutures()`, `resolveFuturesWithErrors()` to platform API
- Add `MONTY_PROGRESS_RESOLVE_FUTURES` tag and `FutureSnapshot` handling in Rust C FFI
- Implement futures support in FFI and WASM packages (WASM stubs with `UnsupportedError`)
- Add tier 13 async/futures ladder fixtures (IDs 170-175)

## 0.3.5

- Add `scriptName`, `excType`, `traceback`, `kwargs`, `callId`, `methodCall` to data models
- Add Rust C FFI accessors and `script_name` parameter for richer run/start metadata
- Reject invalid UTF-8 in native FFI external function names and script names
- Wire FFI bindings to expose new native accessors to Dart
- Wire WASM JS bridge: kwargs, callId, scriptName, excType, and traceback in worker responses
- Fix worker onerror to reject pending promises on crash
- Fix `restore()` state machine to return active instance
- Fix FFI error paths to parse full error JSON (excType, traceback, filename)
- Add ladder test fixtures for tiers 8 (kwargs/callId), 9 (exceptions/traceback), 15 (scriptName)
- Xfail pre-existing try-except and syntax error ladder fixtures
- Add Flutter web extension (dart_monty_web) with 52 unit tests
- Add Flutter web example app with sorting visualizer, TSP, and ladder runner
- Deploy Flutter web app to GitHub Pages at /flutter/

## 0.3.4

- Initial release.
