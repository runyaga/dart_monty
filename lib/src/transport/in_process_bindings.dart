import 'dart:typed_data';

export 'in_process_bindings_stub.dart'
    if (dart.library.io) 'in_process_bindings_ffi.dart';

/// Carries framed bytes and lifecycle calls to the native worker ABI.
abstract interface class InProcessBindings {
  /// Reports the worker's protocol version.
  int get protocolVersion;

  /// Opens a native handle that posts replies to [nativePort].
  int open(int nativePort);

  /// Copies [frame] synchronously and returns the native dispatch status.
  int dispatch(int handle, Uint8List frame);

  /// Marks [handle] for cancellation after its active native call returns.
  int cancel(int handle);

  /// Requests exit and leaves the reply port owned by its receiver.
  int close(int handle);
}
