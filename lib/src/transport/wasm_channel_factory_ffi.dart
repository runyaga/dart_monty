import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:dart_monty/src/transport/in_process_channel.dart';
import 'package:dart_monty/src/transport/monty_channel.dart';
import 'package:dart_monty/src/transport/spawn_handle.dart';
import 'package:dart_monty/src/transport/wasm_channel_factory.dart';
import 'package:ffi/ffi.dart';

const _asset = 'package:dart_monty/src/transport/wasm_channel_factory.dart';

typedef _Init = Int64 Function(Pointer<Void>);
typedef _Version = Uint32 Function();
typedef _Handle = Int64 Function(Int64);
typedef _Dispatch = Int64 Function(Int64, Pointer<Uint8>, Size);

@Native<_Init>(symbol: 'dmw_host_init', assetId: _asset)
external int _init(Pointer<Void> data);

@Native<_Version>(symbol: 'dmw_host_protocol_version', assetId: _asset)
external int _version();

@Native<_Handle>(symbol: 'dmw_host_open', assetId: _asset)
external int _open(int port);

@Native<_Dispatch>(symbol: 'dmw_host_dispatch', assetId: _asset)
external int _dispatch(int handle, Pointer<Uint8> bytes, int length);

@Native<_Handle>(symbol: 'dmw_host_cancel', assetId: _asset)
external int _cancel(int handle);

@Native<_Handle>(symbol: 'dmw_host_close', assetId: _asset)
external int _close(int handle);

/// Creates a lazy wasm channel factory over the bundled host or [libraryPath].
WasmChannelFactory wasmChannelFactory({String? libraryPath}) {
  if (libraryPath == null) _requireBundledHost();

  return _WasmChannelFactoryFfi(libraryPath);
}

void _requireBundledHost() {
  if (Native.addressOf<NativeFunction<_Init>>(_init) == nullptr) {
    throw StateError('dmw_host_init has no address.');
  }
}

typedef _HostPointers = ({
  Pointer<NativeFunction<_Init>> init,
  Pointer<NativeFunction<_Version>> version,
  Pointer<NativeFunction<_Handle>> open,
  Pointer<NativeFunction<_Dispatch>> dispatch,
  Pointer<NativeFunction<_Handle>> cancel,
  Pointer<NativeFunction<_Handle>> close,
});

_HostPointers _hostPointers(DynamicLibrary? library) => library == null
    ? (
        init: Native.addressOf(_init),
        version: Native.addressOf(_version),
        open: Native.addressOf(_open),
        dispatch: Native.addressOf(_dispatch),
        cancel: Native.addressOf(_cancel),
        close: Native.addressOf(_close),
      )
    : (
        init: library.lookup('dmw_host_init'),
        version: library.lookup('dmw_host_protocol_version'),
        open: library.lookup('dmw_host_open'),
        dispatch: library.lookup('dmw_host_dispatch'),
        cancel: library.lookup('dmw_host_cancel'),
        close: library.lookup('dmw_host_close'),
      );

final class _WasmChannelFactoryFfi implements WasmChannelFactory {
  const _WasmChannelFactoryFfi(this._libraryPath);

  final String? _libraryPath;

  @override
  SpawnHandle open() => PendingSpawn(
    (_) async => InProcessChannel.withPort(
      _acquireWasmBindings(_libraryPath),
      ReceivePort(),
      typedFailures: true,
    ),
  );
}

final class _WasmBindings implements InProcessBindings {
  _WasmBindings(_HostPointers pointers)
    : initialize = pointers.init.asFunction(),
      _protocolVersion = pointers.version.asFunction(),
      _openHandle = pointers.open.asFunction(),
      _dispatchFrame = pointers.dispatch.asFunction(),
      _cancelHandle = pointers.cancel.asFunction(),
      _closeHandle = pointers.close.asFunction();

  final int Function(Pointer<Void>) initialize;
  final int Function() _protocolVersion;
  final int Function(int) _openHandle;
  final int Function(int, Pointer<Uint8>, int) _dispatchFrame;
  final int Function(int) _cancelHandle;
  final int Function(int) _closeHandle;

  @override
  int get protocolVersion => _protocolVersion();

  @override
  int open(int nativePort) => _openHandle(nativePort);

  @override
  int dispatch(int handle, Uint8List frame) {
    final bytes = calloc<Uint8>(frame.length);
    try {
      bytes.asTypedList(frame.length).setAll(0, frame);

      return _dispatchFrame(handle, bytes, frame.length);
    } finally {
      calloc.free(bytes);
    }
  }

  @override
  int cancel(int handle) => _cancelHandle(handle);

  @override
  int close(int handle) => _closeHandle(handle);
}

_WasmBindings _acquireWasmBindings(String? path) {
  try {
    final bindings = _WasmBindings(
      _hostPointers(path == null ? null : DynamicLibrary.open(path)),
    );
    if (bindings.initialize(NativeApi.initializeApiDLData) != 0) {
      throw StateError('dmw_host_init rejected Dart API DL initialization.');
    }

    return bindings;
  } on Object catch (error) {
    throw spawnError('Wasm host acquisition failed: $error');
  }
}
