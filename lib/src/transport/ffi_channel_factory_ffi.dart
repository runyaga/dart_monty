import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/ffi_channel_factory.dart';
import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/in_process_channel.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/worker/worker_locator.dart';

/// Creates a lazy in-process channel factory.
FfiChannelFactory ffiChannelFactory() =>
    const _FfiChannelFactoryFfi(Isolation.none);

final class _FfiChannelFactoryFfi implements FfiChannelFactory {
  const _FfiChannelFactoryFfi(this.isolation);

  @override
  final Isolation isolation;

  @override
  SpawnHandle open({String? workerLocation}) => PendingSpawn((_) async {
    try {
      final bindings = workerLocation == null
          ? _bindings
          : createInProcessBindings(libraryPath: workerLocation);

      return InProcessChannel.withPort(bindings, ReceivePort());
    } on Object catch (error) {
      throw spawnError('FFI library acquisition failed: $error');
    }
  });

  @override
  int? pid(MontyChannel channel) => null;

  @override
  int defaultMaxProcesses() => Platform.numberOfProcessors;
}

final InProcessBindings _bindings = _loadBindings();

InProcessBindings _loadBindings() {
  // iOS apps ship no package sources; the library is a bundled code asset.
  if (Platform.isIOS) return createInProcessBindings(libraryPath: null);
  final worker = Isolate.resolvePackageUriSync(
    Uri.parse('package:dart_monty/${workerPackagePath(Abi.current())}'),
  );
  final library = switch (Platform.operatingSystem) {
    'windows' => 'dart_monty_worker.dll',
    'macos' => 'libdart_monty_worker.dylib',
    _ => 'libdart_monty_worker.so',
  };

  return createInProcessBindings(
    libraryPath: worker?.resolve(library).toFilePath(),
  );
}
