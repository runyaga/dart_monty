# Migrate to 0.130.0

`dart_monty` 0.130.0 contains the execution API and values from
`dart_monty_core`. Applications use `Monty` pools and `MontySession`
checkouts. Application runtime extensions require application-owned policy.

This guide covers dart_monty 0.120.x users and dart_monty_core users.
The [changelog](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/CHANGELOG.md)
lists the release changes. The
[export golden](https://github.com/runyaga/dart_monty/blob/v0.130.0-rc.2/tool/export-golden.txt)
records the public API. Tables identify removed names in plain text and
current names in code spans.

## Imports and worker assets

Use `package:dart_monty/dart_monty.dart` for the full application API.
Remove the separate `dart_monty_core` dependency and dependency overrides.

| Import or configuration to replace | 0.130.0 |
|---|---|
| package:dart_monty_core/dart_monty_core.dart | `package:dart_monty/dart_monty.dart` |
| package:dart_monty/core.dart | `package:dart_monty/dart_monty.dart` |
| package:dart_monty_core/dart_monty_core_testing.dart | `package:dart_monty/dart_monty_testing.dart` for `FakeMontySession` |
| package:dart_monty_core/unsafe_callback_file.dart | `package:dart_monty/unsafe_callback_file.dart` for `CallbackFile` and `AbstractFile` |
| hooks.user_defines.dart_monty_core | `hooks.user_defines.dart_monty` |
| dart_monty_core_worker.js, dart_monty_core_worker.wasm | `dart_monty_worker.js`, `dart_monty_worker.wasm` |
| packages/dart_monty_core/assets/ | `packages/dart_monty/assets/` for plain Dart web |
| assets/packages/dart_monty_core/lib/assets | `assets/packages/dart_monty/lib/assets` for Flutter web |

Keep the JavaScript and WASM assets together. A custom `workerLocation`
points to their directory URL. See [installation](install.md) and
[native worker provisioning](../native-worker.md).

## Runtime and bridge execution

Replace MontyRuntime, MontyBridge and WorkerSession execution with a pool
checkout. `feedRun` returns `Future<MontyValue>` directly. `feedStart`
returns a `MontySnapshot` for resumable execution.

0.120.x runtime:

<!-- Uses the removed 0.120.x runtime API. -->
```dart skip
final runtime = await MontyRuntime.start();
try {
  final value = await runtime.execute('6 * 7').result;
  print(value.dartValue);
} finally {
  await runtime.dispose();
}
```

0.130.0 session:

```dart
final result = await Monty.withPool(
  (pool) => pool.withSession((session) => session.feedRun('6 * 7')),
);
print(result.dartValue);
```

Keep one checkout for persistent Python state. Use separate checkouts for
independent execution, including the sandbox: true runtime pattern.
`withSession` closes its checkout and `withPool` closes its pool.
For manual ownership, call `MontySession.close` and `Monty.close`.
A fatal execution failure requires explicit session replacement. Close the
failed session and acquire another checkout.

| 0.120.x runtime surface | 0.130.0 approach |
|---|---|
| ExecutionHandle, CancelToken | Await `feedRun` for the result. Close the session to end execution. Use application cancellation for host callbacks and `closeBounded` for a bounded close. |
| BridgeEvent and BridgeCallStarted, BridgeCallFinished, BridgeChildEvent | Use application events around feeds and callbacks. The package provides no bridge event hierarchy. |
| BridgeFunctionCallArgs, BridgeFunctionCallStart, BridgeFunctionCallEnd, BridgeFunctionCallResult, BridgeFunctionEmit | Record callback arguments and results in application code or a `MontyTelemetry` adapter. |
| BridgeOsCallStart, BridgeOsCallResult | Record OS calls in the supplied `OsHandler` or telemetry adapter. |
| BridgeRunStarted, BridgeRunFinished, BridgeRunError | Await the feed value and catch `MontyError` directly. Use `printCallback` for output. |
| BridgeLogger | Use application logging and a `MontyTelemetry` adapter. |
| HostContext, HostSubExecutor, HostParentRef, buildRunScriptFunction | Capture callback state explicitly. Run independent Python work through a separate checkout and pass its inputs and limits explicitly. |
| MontyExtension, AttachContext, ChildPolicy, ChildSpawnContext, SandboxExtension, EventLoopExtension | Compose ownership, child permissions and event-loop policy in the application. |
| MontyBackendKind | Select `MontyBackend` through `Monty.start` or `Monty.withPool`. Inspect `Monty.isolation` for isolation. |

A callback that acquires a checkout from its own exhausted pool raises
`ReentrantPoolExhaustedError`. Reserve capacity for independent work or use
a separate pool. See [independent work](../tutorials/inputs-and-sub-scripts.md)
and [execution failures](../deep-dives/error-hierarchy.md).

## Options become named parameters

The intermediate core API uses MontyPoolOptions, MontySessionOptions and
FeedOptions. Version 0.130.0 takes their fields as named parameters.
Core callers that already use named parameters retain that call shape.

| Options type to remove | Destination | Parameters |
|---|---|---|
| MontyPoolOptions | `Monty.start`, `Monty.withPool` | `backend`, `requestTimeout`, `maxCheckoutsPerWorker`, `feedDurationLimitGrace`, `turnDurationLimitGrace` |
| MontySessionOptions | `checkout`, `withSession` | `typeCheck`, `typeCheckStubs`, `typeCheckFormat`, `typeCheckColor`, `assertMessageAnnotations`, `printFlushInterval` |
| FeedOptions | `feedRun`, `feedStart` | `mount`, `cwd`, `os`, `skipTypeCheck` |

Intermediate options API:

<!-- Uses the removed options classes. -->
```dart skip
final pool = await Monty.start(
  options: const MontyPoolOptions(requestTimeout: Duration(seconds: 10)),
);
try {
  await pool.withSession(
    (session) => session.feedRun(
      '6 * 7',
      options: const FeedOptions(skipTypeCheck: true),
    ),
    options: const MontySessionOptions(typeCheck: true),
  );
} finally {
  await pool.close();
}
```

0.130.0 named parameters:

```dart
final pool = await Monty.start(
  requestTimeout: const Duration(seconds: 10),
);
try {
  await pool.withSession(
    (session) => session.feedRun('6 * 7', skipTypeCheck: true),
    typeCheck: true,
  );
} finally {
  await pool.close();
}
```

`checkoutTimeout` is optional on both `Monty.start` and `Monty.withPool`.
Its null default waits for a free worker without a deadline. Pool and
session body callbacks accept `FutureOr<T>` results. For FFI, select
`backend: MontyBackend.ffi` and supply `maxFeedDuration` or
`maxTurnDuration` in the checkout's `ResourceLimits`.

## Host functions and argument validation

Replace HostFunction and extension registration with `MontyHostFunction`
values in a feed's `externalLookup`, or `ExternalModule` values in the
checkout's `externalModules`. Callbacks receive positional and keyword
`MontyValue` arguments. Validate their arity, names and types explicitly.
HostFunctionSchema, HostParam and HostParamType have no compatibility API.
Application code owns JSON schemas and argument binding.

0.120.x host function with DispatchMode.future:

<!-- Uses the removed host schema and dispatch APIs. -->
```dart skip
final answer = HostFunction.parity(
  schema: const HostFunctionSchema(name: 'answer'),
  handler: (args, context) async => 42,
  dispatch: DispatchMode.future,
);
```

0.130.0 coroutine:

```dart
final answer = MontyHostFunction(
  'answer',
  coroutine<Object?>((args, kwargs) async {
    if (args.isNotEmpty || kwargs.isNotEmpty) {
      throw const ExternalException('TypeError', 'answer takes no arguments');
    }
    return 42;
  }),
);
await session.feedRun('await answer()', externalLookup: {'answer': answer});
```

`coroutine` makes the Python call awaitable. A plain callback replaces
DispatchMode.sync. A returned Dart future alone does not request coroutine
semantics. HostFunctionHandler and ParityHostFunctionHandler become callbacks
with the `MontyHostFunction` constructor signature.

For core callers, MontyHostFunction.parity becomes the const unnamed
`MontyHostFunction` constructor, and parityCoroutine becomes
`coroutine<Object?>`. Function, method and `OsHandler` callbacks accept
`FutureOr<Object?>` results. Null becomes Python `None`, convertible Dart
values convert, and `MontyValue` results pass through. Field and property
callbacks accept nullable results. `ClassType` accepts nullable input and
output for its `convertValue` callback.

See [host calls](../tutorials/host-functions-intro.md) and
[host modules](../reference/host-modules.md).

## OS policy and filesystem composition

`OsPolicy` takes typed datetime, timezone and random-start policies.

Core string policy API:

<!-- Uses the removed string modes and fixedTimezone parameter. -->
```dart skip
const policy = OsPolicy(
  datetime: 'system',
  fixedTimezone: TimeZone(3600, name: 'CET'),
  randomStart: 'system',
);
```

0.130.0 policy objects:

```dart
const policy = OsPolicy(
  datetime: DateTimePolicy.system(),
  timezone: TimeZonePolicy.fixed(
    MontyTimeZone(offsetSeconds: 3600, name: 'CET'),
  ),
  randomStart: RandomStartPolicy.system(),
);
```

| Configuration to replace | 0.130.0 |
|---|---|
| String datetime modes, fixedDatetime | `DateTimePolicy.system`, `DateTimePolicy.callHost` or `DateTimePolicy.fixed` through `datetime` |
| String timezone modes, fixedTimezone, TimeZone | `TimeZonePolicy.utc`, `TimeZonePolicy.named` or `TimeZonePolicy.fixed` with `MontyTimeZone` through `timezone` |
| String random modes and randomSeed | `RandomStartPolicy.system`, `RandomStartPolicy.callHost` or `RandomStartPolicy.seeded` with `RandomSeed` through `randomStart` |
| Uncapped policy sleep | `sleepSystemMax: uncappedSleep`. Null keeps the 10-second default. `OSAccess(maxSleep: null)` leaves host sleeps uncapped. |
| fsHandler, memoryFsHandler, sandboxedFsHandler | Supply `OSAccess` through a feed's `os` callback and explicit `mount` entries. |
| readOnlyHandler, overlayFsHandler | Choose mount `mode: 'read-only'` or `mode: 'overlay'` and compose application permissions explicitly. |
| Workspace, DiskBacking, WorkspaceTransfers, PersistentTransfer and workspace policy | Own storage, persistence and transfer policy in the application. Compose `DirectorySource`, `MountDir` and `MemoryFile` as needed. There is no workspace compatibility layer. |

`RandomSeed.bytes` accepts `List<int>`. See
[OS access](../reference/os-access.md) and
[directory mounts](../reference/host-directory-mounts.md).

## Values, host objects and mounts

| API or use to replace | 0.130.0 |
|---|---|
| MontyClassProxy.instanceId | `MontyClassProxy.id` |
| MontyNamedTuple.values and values: | `MontyNamedTuple.items` and `items:` |
| DirectorySnapshot, DirectorySource.snapshot() | `DirectoryTree`, `DirectorySource.tree()`. Tree `files` and `directories` default to empty collections. |
| MontyDateTime.timezoneName, MontyTime.timezoneName | `MontyDateTime.timeZoneName`, `MontyTime.timeZoneName` |
| Required MontyTime.microsecond | Optional `microsecond`, default `0` |
| Date-time values without fold | `MontyDateTime` accepts `fold`, default `0`. The Dart wrapper retains it and the upstream wire value omits it. |
| Const collection wrappers or mutation of supplied collections | `MontyBytes`, `MontyList`, `MontyTuple`, `MontyDict`, `MontySet`, `MontyFrozenSet` and `MontyNamedTuple` use non-const constructors and copy collections into unmodifiable storage. Separately constructed equal containers have distinct identity. |
| Mutable MontyBytes.value or dartValue | Both return unmodifiable `Uint8List`. Out-of-range bytes raise `ArgumentError`. `MontyValue.fromDart` preserves the bytes projection as bytes. |
| Private projection helpers | Use `MontyValue.dartValue` or public value patterns. |
| Read HostClass.instance, attributes, methods or construct | Retain constructor arguments separately. These members are constructor-only configuration. |
| Read ClassType.policies, init or instancePolicies, or ClassInstance.policies | Retain constructor arguments separately. `ClassInstance` accepts omitted `policies` and exposes nothing by default. `ClassType` places named `id` last. |
| ClassInstance convertValue: | Supply `convertValue` to `ClassType`. |
| ExternalModule with non-string attribute keys | Supply `Map<String, Object?>`. |
| ExternalModule.attrValue | Read `publicAttrs` and call `MontyValue.fromDart` for ordinary values. Preserve nested `ExternalModule` values. |
| Mutable module attribute storage | `ExternalModule` holds a shallow immutable map. `attrs` and `publicAttrs` return mutable copies with shared attribute values. Proxy `attrs` maps on `MontyClassProxy` and `MontyClassTypeProxy` retain their supplied mutable maps. |
| MemoryFile.content assignment | Call `MemoryFile.writeContent`. |
| Read MountDir.writeBytesLimit or memoryUsageLimit | Retain constructor arguments separately. |
| Nonnullable MountDir.hostPath | `MountDir.hostPath` returns `String?`, with null for source mounts. |
| CallbackFile.read or write assignment | Supply callbacks at construction and keep mutable state in their closures. |
| Test-only file-handle predicates | `MontyFileHandle.binary`, `MontyFileHandle.readable` and `MontyFileHandle.writable` support production callers. |

See [values](values.md) for conversion and host object policies.

## Errors, snapshots, testing and telemetry

| API or use to replace | 0.130.0 |
|---|---|
| Catch FrameTooLargeException | Catch `MontyRuntimeError` for oversized session requests. |
| TransportFeatureNotYetSupportedException transport: String | Supply `backend: MontyBackend` and inspect `TransportFeatureNotYetSupportedException.backend`. |
| MontySessionChannelPid, channelPid | Use `MontySession.workerPid`. Browser and FFI sessions return null. |
| ExternalException with an omitted message | Supply the message explicitly, including null for no message. |
| Suspension-specific common operations | `SuspendedSnapshot` exposes `resumeAuto`, `dump`, `position`, `scriptName` and `traceContext` across suspension types. |
| FakeMontySession.willLookUp | `willLookup` |
| FakeMontySession.willCall(eager:), willCallOs(eager:) | `allowEagerAwait:` |
| FakeMontySession.willPrint(text, stream: ...) | `willPrint(stream, text)` |
| MontyTelemetry.startSpan second positional parameter parent | The same positional parameter, named `context` |
| MontyTelemetry.currentContext() | `MontyTelemetry.currentContext` getter |
| MontyTelemetry.recordMetric with separate metric fields | Accept a `MontyMetric` and required named `context` argument. |
| TelemetryHub fan-out | Install a `MontyTelemetry` adapter with `instrumentTelemetry`. |
| Exhaustive backend and isolation switches | Include `MontyBackend.ffiWasm` and `Isolation.wasm`. |

WorkerSession, TelemetryHub and the options classes are intermediate core
migration names. Packaged off-page Dart hosting, forced dart2wasm callback
semantics, application registry generation and validation, caller/split RPC,
and heartbeat watchdogs require application-owned replacements.

For the older MontyRepl and Monty(code).run() APIs, use a pool checkout.
Keep a checkout across feeds for REPL state, close it with `close`, and use
`dump` and `loadSession` for persistence. Snapshot objects resume suspensions.

See [fake sessions](../reference/fake-session.md),
[telemetry](../reference/telemetry.md) and
[suspend and restore](suspend-and-restore.md).
