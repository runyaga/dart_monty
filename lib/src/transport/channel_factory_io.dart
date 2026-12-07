/// The native channel factory: a worker process per channel, or in-process
/// FFI on iOS.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/c_environment.dart';
import 'package:dart_monty/src/transport/channel_factory.dart'
    show ChannelFactory;
import 'package:dart_monty/src/transport/ffi_channel_factory.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/native_backend.dart';
import 'package:dart_monty/src/transport/process_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/wasm_channel_factory.dart';
import 'package:dart_monty/src/transport/wasm_host_guidance.dart';
import 'package:dart_monty/src/transport/worker/worker_locator.dart';
import 'package:dart_monty/src/transport/worker/worker_manifest_data.dart';

/// The native transport: one worker process per channel, or in-process FFI
/// on iOS.
ChannelFactory platformChannelFactory([
  MontyBackend backend = MontyBackend.platformDefault,
]) => switch (nativeBackend(backend, ios: Platform.isIOS)) {
  MontyBackend.process => const _ChannelFactoryIo(Isolation.process),
  MontyBackend.ffi => ffiChannelFactory(),
  MontyBackend.ffiWasm => _wasmFactory(),
  final unavailable => throw MontyBackendException(
    unavailable,
    'Backend unavailable on this platform.',
  ),
};

final class _ChannelFactoryIo implements ChannelFactory {
  const _ChannelFactoryIo(this.isolation);

  @override
  final Isolation isolation;

  /// Starts a worker process: the executable at [workerLocation], or the one
  /// `locateWorker` finds.
  ///
  /// A process cannot be stopped while it is being started. Cancelling then
  /// kills it as soon as it exists.
  @override
  SpawnHandle open({String? workerLocation}) => PendingSpawn((_) async {
    final launch = await locateWorker(
      explicit: workerLocation == null
          ? null
          : WorkerExecutable(workerLocation),
    );

    return ProcessChannel.spawn(launch);
  });

  /// [channel]'s process id: a worker process's, else (a channel some test
  /// or harness made) null.
  @override
  int? pid(MontyChannel channel) =>
      channel is ProcessChannel ? channel.pid : null;

  /// The processor count, as upstream's `available_parallelism`.
  @override
  int defaultMaxProcesses() => Platform.numberOfProcessors;
}

ChannelFactory _wasmFactory() {
  final library = environmentValue('DMW_HOST_LIBRARY');
  if (library != null && library.isNotEmpty) {
    return _WasmPoolFactory(wasmChannelFactory(libraryPath: library));
  }
  final factory = _resolveBundledWasmFactory();
  if (factory == null) {
    throw MontyBackendException(
      MontyBackend.ffiWasm,
      wasmHostMissingMessage(
        bundledWorkerManifest,
        workerHostKey(Abi.current()),
      ),
    );
  }

  return _WasmPoolFactory(factory);
}

WasmChannelFactory? _resolveBundledWasmFactory() {
  try {
    return wasmChannelFactory();
    // The VM reports unresolved native assets as ArgumentError.
    // ignore: avoid_catching_errors
  } on ArgumentError {
    return null;
    // A resolved host without its symbols is present but unusable.
    // ignore: avoid_catching_errors
  } on StateError catch (error) {
    throw _unusableWasmHost(error);
  }
}

/// The refusal for a bundled wasm host that resolved without its symbols.
MontyBackendException _unusableWasmHost(Object error) => MontyBackendException(
  MontyBackend.ffiWasm,
  'The bundled wasm host is present but unusable: $error',
);

final class _WasmPoolFactory implements ChannelFactory {
  const _WasmPoolFactory(this._factory);
  final WasmChannelFactory _factory;

  @override
  Isolation get isolation => Isolation.wasm;

  @override
  SpawnHandle open({String? workerLocation}) => _factory.open();

  @override
  int? pid(MontyChannel channel) => null;

  @override
  int defaultMaxProcesses() => Platform.numberOfProcessors;
}
