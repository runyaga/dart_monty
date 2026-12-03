# API guide

Every public name appears once. Import `package:dart_monty/dart_monty.dart`
for the supported API. The links open the generated API reference on pub.dev.

See [Execution API](../user/api-reference.md) for pool and session usage.

## `dart_monty.dart`

| Name | Kind | Description |
| --- | --- | --- |
| [`ExternalException`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ExternalException-class.html) | class | Carries a Python exception returned by the host for one call. |
| [`ExternalModule`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ExternalModule-class.html) | class | Provides a host module for sandbox imports. |
| [`Frame`](https://pub.dev/documentation/dart_monty/latest/dart_monty/Frame-class.html) | class | Represents one read-only Python traceback frame. |
| [`Isolation`](https://pub.dev/documentation/dart_monty/latest/dart_monty/Isolation.html) | enum | Describes the isolation provided by the selected transport. |
| [`Monty`](https://pub.dev/documentation/dart_monty/latest/dart_monty/Monty-class.html) | class | Owns Python workers and dedicates one to each checked-out session. |
| [`MontyBackend`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyBackend.html) | enum | Selects the transport for every interpreter in a pool. |
| [`MontyBackendException`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyBackendException-class.html) | class | Refuses an unsupported backend or an FFI checkout without a duration. |
| [`MontyBool`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyBool-class.html) | class | Represents a Python `bool` value. |
| [`MontyBytes`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyBytes-class.html) | class | Represents a Python `bytes` value. |
| [`MontyCrashedError`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyCrashedError-class.html) | class | Reports worker death, a deadline termination or a protocol violation that finishes the session. |
| [`MontyDecimal`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyDecimal-class.html) | class | Represents a Python `decimal.Decimal` with its exact decimal text. |
| [`MontyDict`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyDict-class.html) | class | Represents a Python `dict` value. |
| [`MontyError`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyError-class.html) | class | Provides the common error type for sandbox failures. |
| [`MontyExceptionValue`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyExceptionValue-class.html) | class | Represents a Python exception object passed as a value. |
| [`MontyFloat`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyFloat-class.html) | class | Represents a Python `float` value (including NaN and infinities). |
| [`MontyInt`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyInt-class.html) | class | Represents a Python `int` value. |
| [`MontyList`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyList-class.html) | class | Represents a Python `list` value. |
| [`MontyNone`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyNone-class.html) | class | Represents a Python `None` value. |
| [`MontyRuntimeError`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyRuntimeError-class.html) | class | Reports an uncaught Python runtime exception. |
| [`MontySession`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontySession-class.html) | class | Keeps Python state on a dedicated worker until the session closes. |
| [`MontyString`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyString-class.html) | class | Represents a Python `str` value. |
| [`MontySyntaxError`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontySyntaxError-class.html) | class | Reports a Python parse failure. |
| [`MontyTuple`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyTuple-class.html) | class | Represents a Python `tuple` value. |
| [`MontyTypingError`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyTypingError-class.html) | class | Reports type-check diagnostics for a rejected snippet and leaves the session usable. |
| [`MontyValue`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyValue-class.html) | class | Represents a typed Python value crossing the Rust-Dart boundary. |
| [`OSAccess`](https://pub.dev/documentation/dart_monty/latest/dart_monty/OSAccess-class.html) | class | Provides upstream's memory filesystem and host OS defaults as a callable `OsHandler`. |
| [`OsCallNotHandledException`](https://pub.dev/documentation/dart_monty/latest/dart_monty/OsCallNotHandledException-class.html) | class | Declines an OS call when thrown synchronously by an `OsHandler`. |
| [`OsHandler`](https://pub.dev/documentation/dart_monty/latest/dart_monty/OsHandler.html) | typedef | Answers an OS call after no mount handles it. |
| [`ReentrantPoolExhaustedError`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ReentrantPoolExhaustedError-class.html) | class | Reports a host callback that requests a worker from its own pool with no free slot. |
| [`ResourceLimits`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ResourceLimits-class.html) | class | Configures the resource limits that apply to one session. |
| [`TransportFeatureNotYetSupportedException`](https://pub.dev/documentation/dart_monty/latest/dart_monty/TransportFeatureNotYetSupportedException-class.html) | class | Identifies a capability that the selected transport does not yet support. |

## More public API names

| Name | Kind | Description |
| --- | --- | --- |
| [`AbstractFile`](https://pub.dev/documentation/dart_monty/latest/dart_monty/AbstractFile-class.html) | class | Represents a host file in the in-memory namespace of `OSAccess`. |
| [`ClassInstance`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ClassInstance-class.html) | class | Exposes a host object to the sandbox. |
| [`ClassType`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ClassType-class.html) | class | Exposes a host class to the sandbox. |
| [`CollectStreams`](https://pub.dev/documentation/dart_monty/latest/dart_monty/CollectStreams-class.html) | class | Collects printed fragments as ordered stream and text records. |
| [`CollectString`](https://pub.dev/documentation/dart_monty/latest/dart_monty/CollectString-class.html) | class | Collects printed text from both streams in delivery order. |
| [`DirectorySource`](https://pub.dev/documentation/dart_monty/latest/dart_monty/DirectorySource-class.html) | class | Owns an in-memory directory tree that a mount can expose to the sandbox. |
| [`DirectoryTree`](https://pub.dev/documentation/dart_monty/latest/dart_monty/DirectoryTree-class.html) | class | Represents an immutable copy of a directory tree. |
| [`ExternalFuture`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ExternalFuture-class.html) | class | Represents an asynchronous call with a pending sandbox future settled through `FutureSnapshot`. |
| [`ExternalResult`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ExternalResult-class.html) | class | Represents a host answer to a suspended call. |
| [`ExternalReturnValue`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ExternalReturnValue-class.html) | class | Carries the return value of a host call. |
| [`ExternalSettledResult`](https://pub.dev/documentation/dart_monty/latest/dart_monty/ExternalSettledResult-class.html) | class | Settles a host call with a value or an exception. |
| [`FunctionSnapshot`](https://pub.dev/documentation/dart_monty/latest/dart_monty/FunctionSnapshot-class.html) | class | Represents a suspension on a host function call or an OS call. |
| [`FutureSnapshot`](https://pub.dev/documentation/dart_monty/latest/dart_monty/FutureSnapshot-class.html) | class | Represents a suspension in which every sandbox task waits for pending futures. |
| [`HostClass`](https://pub.dev/documentation/dart_monty/latest/dart_monty/HostClass-class.html) | class | Describes a Dart class by its Python name and exposed members. |
| [`InterpreterCloseReceipt`](https://pub.dev/documentation/dart_monty/latest/dart_monty/InterpreterCloseReceipt-class.html) | class | Records immutable interpreter close facts for cleanup ownership. |
| [`MemoryFile`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MemoryFile-class.html) | class | Stores mutable in-memory file content as a `String` or `Uint8List`. |
| [`MontyBigInt`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyBigInt-class.html) | class | Represents a Python `int` with magnitude beyond `2^53`. |
| [`MontyClassProxy`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyClassProxy-class.html) | class | Represents a Python class instance with its class, instance ID and attributes. |
| [`MontyClassTypeProxy`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyClassTypeProxy-class.html) | class | Represents a Python class crossing the host boundary with its name, ID, host-defined flag, dataclass flag and attributes. |
| [`MontyComplete`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyComplete-class.html) | class | Carries the output of a completed run. |
| [`MontyComplex`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyComplex-class.html) | class | Represents a Python `complex` value. |
| [`MontyDate`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyDate-class.html) | class | Represents a Python `datetime.date` value. |
| [`MontyDateTime`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyDateTime-class.html) | class | Represents a Python `datetime.datetime` value. |
| [`MontyEllipsis`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyEllipsis-class.html) | class | Represents Python's `Ellipsis` (`...`). |
| [`MontyFileHandle`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyFileHandle-class.html) | class | Represents a virtual file handle returned by the host for Python's `open()`. |
| [`MontyFrozenSet`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyFrozenSet-class.html) | class | Represents a Python `frozenset` value. |
| [`MontyHostFunction`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyHostFunction-class.html) | class | Represents a named Python callable backed by a host function. |
| [`MontyMetric`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyMetric-class.html) | class | Carries one metric measurement to a host telemetry adapter. |
| [`MontyNamedTuple`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyNamedTuple-class.html) | class | Represents a Python `collections.namedtuple` value. |
| [`MontyNotImplemented`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyNotImplemented-class.html) | class | Represents Python's `NotImplemented` singleton. |
| [`MontyPath`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyPath-class.html) | class | Represents a Python `pathlib.Path` value. |
| [`MontySet`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontySet-class.html) | class | Represents a Python `set` value. |
| [`MontySnapshot`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontySnapshot-class.html) | class | Represents the completion or current suspension reached by a feed. |
| [`MontyStdTypeProxy`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyStdTypeProxy-class.html) | class | Represents a Python builtin function or type visible to the host. |
| [`MontyTelemetry`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyTelemetry-class.html) | class | Receives Monty's records for the host's telemetry SDK. |
| [`MontyTime`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyTime-class.html) | class | Represents a Python `datetime.time` value. |
| [`MontyTimeDelta`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyTimeDelta-class.html) | class | Represents a Python `datetime.timedelta` value. |
| [`MontyTimeZone`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MontyTimeZone-class.html) | class | Represents a Python `datetime.timezone` value. |
| [`MountDir`](https://pub.dev/documentation/dart_monty/latest/dart_monty/MountDir-class.html) | class | Maps a native host directory or in-memory source into Python's filesystem. |
| [`NameLookupSnapshot`](https://pub.dev/documentation/dart_monty/latest/dart_monty/NameLookupSnapshot-class.html) | class | Represents a suspension on an unresolved sandbox name. |
| [`OsPolicy`](https://pub.dev/documentation/dart_monty/latest/dart_monty/OsPolicy-class.html) | class | Configures session clocks, timezone, sleep, initial randomness and host delegation. |
| [`PrintCallback`](https://pub.dev/documentation/dart_monty/latest/dart_monty/PrintCallback.html) | typedef | Receives a printed stream and text fragment. |
| [`RandomSeed`](https://pub.dev/documentation/dart_monty/latest/dart_monty/RandomSeed-class.html) | class | Represents a `random.seed()` argument with distinct integer, float, string and bytes constructors. |
| [`SourceRange`](https://pub.dev/documentation/dart_monty/latest/dart_monty/SourceRange-class.html) | class | Identifies the source location of a suspension. |
| [`StatResult`](https://pub.dev/documentation/dart_monty/latest/dart_monty/StatResult-class.html) | class | Builds named stat tuples accepted by the worker. |
| [`SuspendedSnapshot`](https://pub.dev/documentation/dart_monty/latest/dart_monty/SuspendedSnapshot-class.html) | class | Shares snapshot operations across suspension kinds. |
| [`coroutine`](https://pub.dev/documentation/dart_monty/latest/dart_monty/coroutine.html) | function | Marks a host function as a Python coroutine. |
| [`instrumentTelemetry`](https://pub.dev/documentation/dart_monty/latest/dart_monty/instrumentTelemetry.html) | function | Installs the telemetry adapter for this isolate's lifetime. |
| [`runMontyWorkerIfChild`](https://pub.dev/documentation/dart_monty/latest/dart_monty/runMontyWorkerIfChild.html) | function | Serves a worker child or arms self-relaunch in the current isolate on platforms with native worker support. |
| [`runWithSessionTelemetry`](https://pub.dev/documentation/dart_monty/latest/dart_monty/runWithSessionTelemetry.html) | function | Attributes telemetry records to a session ID through asynchronous continuations of a callback. |

## `dart_monty_testing.dart`

| Name | Kind | Description |
| --- | --- | --- |
| [`FakeAnswer`](https://pub.dev/documentation/dart_monty/latest/dart_monty_testing/FakeAnswer.html) | typedef | Records one host answer from a fake session. |
| [`FakeMontySession`](https://pub.dev/documentation/dart_monty/latest/dart_monty_testing/FakeMontySession-class.html) | class | Drives host code from a queued worker script without running Python. |

## `unsafe_callback_file.dart`

| Name | Kind | Description |
| --- | --- | --- |
| [`CallbackFile`](https://pub.dev/documentation/dart_monty/latest/unsafe_callback_file/CallbackFile-class.html) | class | Provides a virtual file backed by uncached synchronous host callbacks. |

## MontyValue types

The Dart column describes `dartValue`, including conversions of stored fields.
Tagged maps retain type metadata. Host wrappers retain their Dart objects.

| Subtype | Python type or value | Dart value |
| --- | --- | --- |
| `ClassInstance` | Host class instance | The wrapped host object. |
| `ClassType` | Host class | The wrapped `HostClass<T>` descriptor. |
| `ExternalModule` | Host module | The `ExternalModule` itself, registered through `externalModules` rather than passed as an ordinary sandbox value. |
| `MontyBigInt` | `int` beyond magnitude `2^53` | `BigInt`. |
| `MontyBool` | `bool` | `bool`. |
| `MontyBytes` | `bytes` | `Uint8List` of bytes. |
| `MontyClassProxy` | Class instance | Tagged `Map<String, Object?>` with class, instance ID and attributes. |
| `MontyClassTypeProxy` | Class | Tagged `Map<String, Object?>` with class name, ID, flags and attributes. |
| `MontyComplex` | `complex` | Tagged `Map<String, Object?>` with real and imaginary components. |
| `MontyDate` | `datetime.date` | Local `DateTime` from year, month and day. |
| `MontyDateTime` | `datetime.datetime` | UTC `DateTime` at the instant for an aware value, or local `DateTime` from the fields for a naive value. |
| `MontyDecimal` | `decimal.Decimal` | The `MontyDecimal` itself. `value` retains the exact decimal text, including scale, sign and NaN payload. |
| `MontyDict` | `dict` | `Map<String, Object?>` for all-string keys, or `List<List<Object?>>` of two-element key-value lists otherwise. |
| `MontyEllipsis` | `Ellipsis` (`...`) | The `MontyEllipsis` itself. |
| `MontyExceptionValue` | Exception object | Tagged `Map<String, Object?>` with exception type and message. |
| `MontyFileHandle` | File object from `open()` | Tagged `Map<String, Object?>` with path, mode and position. |
| `MontyFloat` | `float` | `double`, including NaN and infinities. |
| `MontyFrozenSet` | `frozenset` | `List<Object?>` of converted elements. |
| `MontyHostFunction` | Host callable | `FutureOr<MontyValue> Function(List<MontyValue>, Map<String, MontyValue>)`. The constructor accepts a callback returning `FutureOr<Object?>` and converts its result to `MontyValue`. |
| `MontyInt` | `int` | `int`. |
| `MontyList` | `list` | `List<Object?>` of converted items. |
| `MontyNamedTuple` | `collections.namedtuple` instance | Tagged `Map<String, Object?>` with type name, field names and encoded values. |
| `MontyNone` | `None` | `null`. |
| `MontyNotImplemented` | `NotImplemented` | The `MontyNotImplemented` itself. |
| `MontyPath` | `pathlib.Path` | Normalized path `String`. |
| `MontySet` | `set` | `List<Object?>` of converted elements. |
| `MontyStdTypeProxy` | Builtin function or type | The builtin name as a `String`. |
| `MontyString` | `str` | `String`. |
| `MontyTime` | `datetime.time` | The `MontyTime` itself, with time components, optional offset and timezone name, and fold flag. |
| `MontyTimeDelta` | `datetime.timedelta` | Exact `Duration`, or `StateError` if the platform cannot represent the microsecond count exactly. |
| `MontyTimeZone` | `datetime.timezone` | Tagged `Map<String, Object?>` with offset seconds and optional name. |
| `MontyTuple` | `tuple` | `List<Object?>` of converted items. |
