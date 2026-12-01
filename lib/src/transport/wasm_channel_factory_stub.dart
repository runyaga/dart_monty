import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/wasm_channel_factory.dart';

/// Refuses wasm host acquisition on platforms without FFI.
WasmChannelFactory wasmChannelFactory({String? libraryPath}) =>
    throw MontyBackendException(
      MontyBackend.ffiWasm,
      'ffiWasm host $libraryPath requires FFI on this platform.',
    );
