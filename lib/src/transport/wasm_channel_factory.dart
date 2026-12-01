import 'package:dart_monty/src/transport/spawn_handle.dart';

export 'wasm_channel_factory_stub.dart'
    if (dart.library.ffi) 'wasm_channel_factory_ffi.dart';

/// Starts wasm host sessions for internal transport callers.
abstract interface class WasmChannelFactory {
  /// Opens a session on the reactor embedded in the host library.
  SpawnHandle open();
}
