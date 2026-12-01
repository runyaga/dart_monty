import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/ffi_channel_factory.dart';

/// Refuses native library acquisition on this platform.
FfiChannelFactory ffiChannelFactory() => throw const MontyBackendException(
  MontyBackend.ffi,
  'FFI unavailable on this platform.',
);
