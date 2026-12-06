/// Runs restricted Python through a process worker, in-process FFI, or a
/// browser Web Worker. In-process FFI provides no process isolation.
///
/// The package does not follow semantic versioning. The package expects to
/// stabilize its API and adopt semantic versioning within one to three months.
///
/// ## Quick start
///
/// ```dart
/// import 'package:dart_monty/dart_monty.dart';
///
/// final value = await Monty.withPool(
///   (monty) => monty.withSession((session) async {
///     await session.feedRun('x = 42');
///     return session.feedRun('x + 1');
///   }),
/// );
/// print(value); // MontyInt(43)
/// ```
///
/// `OsHandler` names OS callbacks.
/// `PrintCallback` names print callbacks.
/// Host functions use function shapes directly.
library;

// Every export line names what it exports, so a name added to a file under
// src/ stays internal until it is listed here.

export 'src/core/collect_streams.dart' show CollectStreams, CollectString;
export 'src/core/diagnostic_format.dart' show DiagnosticFormat;
export 'src/core/host_answers.dart'
    show ModuleRegistration, OsHandler, coroutine;
// Caller: session configuration selects bindings and handles checkout failures.
export 'src/core/host_bindings.dart'
    show FrozenHostDeclaration, HostBindings, HostStubCollision;
export 'src/core/monty.dart' show Monty;
export 'src/core/monty_session.dart' show MontySession;
export 'src/core/mount/abstract_file.dart' show AbstractFile;
export 'src/core/mount/directory_source.dart' show DirectorySource;
export 'src/core/mount/file_content.dart'
    show BytesFileContent, FileContent, TextFileContent;
export 'src/core/mount/memory_file.dart' show MemoryFile;
export 'src/core/mount/mount_dir.dart' show MountDir;
export 'src/core/mount/mount_mode.dart' show MountMode;
export 'src/core/mount/os_access.dart' show OSAccess, maxTotalFileBytesDefault;
export 'src/core/mount/stat_result.dart' show StatResult;
export 'src/core/os_policy.dart'
    show
        DateTimePolicy,
        OsPolicy,
        ProcessTimeMode,
        RandomSeed,
        RandomStartPolicy,
        SleepMode,
        TimeZonePolicy,
        uncappedSleep;
export 'src/core/proto_session.dart' show PrintCallback;
export 'src/core/reentrant_pool_exhausted_error.dart'
    show ReentrantPoolExhaustedError;
export 'src/core/resource_limits.dart' show ResourceLimits;

// Caller: declaration consumers inspect metadata and catch contract errors.
export 'src/protocol/declarations/host_default.dart'
    show
        DuplicateHostDeclaration,
        HostAttribute,
        HostCall,
        HostCallableShape,
        HostCallbackContractError,
        HostCodec,
        HostConstructor,
        HostDefault,
        HostMember,
        HostMemberKind,
        HostParameter,
        HostParameterKind,
        HostParameters,
        HostSignature,
        HostType,
        HostTypeKind,
        HostTypes,
        HostUnion,
        InvalidHostDeclaration,
        UndeclaredHostCallable;
export 'src/protocol/declarations/host_optional.dart' show HostOptional;
export 'src/protocol/duration_conversion_exception.dart'
    show DurationConversionException;
export 'src/protocol/host_objects.dart'
    show ClassInstance, ClassType, ExposurePolicies, ExposurePolicy, HostClass;
export 'src/protocol/interpreter_close_receipt.dart'
    show InterpreterCloseReceipt;
export 'src/protocol/monty_backend.dart'
    show Isolation, MontyBackend, MontyBackendException;
export 'src/protocol/monty_error.dart'
    show
        ExceptionDisplayFormat,
        Frame,
        MontyCrashedError,
        MontyError,
        MontyRuntimeError,
        MontySyntaxError,
        MontyTypingError;
export 'src/protocol/monty_snapshot.dart'
    show
        ExternalException,
        ExternalFuture,
        ExternalResult,
        ExternalReturnValue,
        ExternalSettledResult,
        FunctionSnapshot,
        FutureSnapshot,
        MontyComplete,
        MontySnapshot,
        NameLookupSnapshot,
        SourceRange,
        SuspendedSnapshot;
export 'src/protocol/mount/directory_tree.dart' show DirectoryTree;
export 'src/protocol/native_mount_unavailable_exception.dart'
    show NativeMountUnavailableException;
export 'src/protocol/python_exception.g.dart' show PythonException;
export 'src/protocol/transport_feature_not_yet_supported_exception.dart'
    show TransportFeatureNotYetSupportedException;
export 'src/protocol/values/monty_value.dart'
    show
        BuiltinKind,
        ExternalFunction,
        ExternalModule,
        MontyBigInt,
        MontyBool,
        MontyBytes,
        MontyClassProxy,
        MontyClassTypeProxy,
        MontyComplex,
        MontyDate,
        MontyDateTime,
        MontyDecimal,
        MontyDict,
        MontyEllipsis,
        MontyExceptionValue,
        MontyFileHandle,
        MontyFloat,
        MontyFrozenSet,
        MontyInt,
        MontyList,
        MontyNamedTuple,
        MontyNone,
        MontyNotImplemented,
        MontyPath,
        MontySet,
        MontyStdTypeProxy,
        MontyString,
        MontyTime,
        MontyTimeDelta,
        MontyTimeZone,
        MontyTuple,
        MontyValue;
export 'src/protocol/values/os_call_not_handled_exception.dart'
    show OsCallNotHandledException;
export 'src/transport/telemetry/telemetry.dart'
    show
        MontyMetric,
        MontyTelemetry,
        instrumentTelemetry,
        runWithSessionTelemetry;
export 'src/transport/worker/self_relaunch_stub.dart'
    if (dart.library.ffi) 'src/transport/worker/self_relaunch.dart'
    show runMontyWorkerIfChild;
