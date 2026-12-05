import 'dart:io';
import 'dart:isolate';

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/ffi_channel_factory.dart';
import 'package:dart_monty/src/transport/ffi_library_resolver_ffi.dart';
import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/in_process_channel.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/successful_value_cache.dart';

/// Creates a lazy in-process channel factory.
FfiChannelFactory ffiChannelFactory() =>
    const _FfiChannelFactoryFfi(Isolation.none);

final class _FfiChannelFactoryFfi implements FfiChannelFactory {
  const _FfiChannelFactoryFfi(this.isolation);

  @override
  final Isolation isolation;

  @override
  SpawnHandle open({String? workerLocation}) => PendingSpawn(
    (_) async => InProcessChannel.withPort(
      _acquireBindings(workerLocation),
      ReceivePort(),
    ),
  );

  @override
  int? pid(MontyChannel channel) => null;

  @override
  int defaultMaxProcesses() => Platform.numberOfProcessors;
}

final _bindings = SuccessfulValueCache<InProcessBindings>(_defaultLoadBindings);

InProcessBindings get _resolvedBindings => _bindings.value;

InProcessBindings _defaultLoadBindings() => resolveFfiLibrary(
  loadBundled: () => createInProcessBindings(libraryPath: null),
  resolvePackage: Isolate.resolvePackageUriSync,
  fileExists: (path) => File(path).existsSync(),
  loadPackage: (path) => createInProcessBindings(libraryPath: path),
);

InProcessBindings _acquireBindings(String? workerLocation) {
  try {
    return workerLocation == null
        ? _resolvedBindings
        : createInProcessBindings(libraryPath: workerLocation);
  } on Object catch (error) {
    throw spawnError('FFI library acquisition failed: $error');
  }
}
