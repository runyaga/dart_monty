import 'dart:ffi';
import 'dart:typed_data';

import 'package:dart_monty/src/transport/in_process_bindings.dart';
import 'package:ffi/ffi.dart';

const _asset = 'package:dart_monty/src/transport/worker/self_relaunch.dart';

typedef _Init = Int64 Function(Pointer<Void>);
typedef _Version = Uint32 Function();
typedef _Handle = Int64 Function(Int64);
typedef _Dispatch = Int64 Function(Int64, Pointer<Uint8>, Size);

@Native<_Init>(symbol: 'dmn_init', assetId: _asset)
external int _init(Pointer<Void> data);

@Native<_Version>(symbol: 'dmn_protocol_version', assetId: _asset)
external int _version();

@Native<_Handle>(symbol: 'dmn_open', assetId: _asset)
external int _open(int port);

@Native<_Dispatch>(symbol: 'dmn_dispatch', assetId: _asset)
external int _dispatch(int handle, Pointer<Uint8> bytes, int length);

@Native<_Handle>(symbol: 'dmn_cancel', assetId: _asset)
external int _cancel(int handle);

@Native<_Handle>(symbol: 'dmn_close', assetId: _asset)
external int _close(int handle);

/// Resolves the worker library and initializes Dart API DL.
InProcessBindings createInProcessBindings({required String? libraryPath}) {
  final bindings = _InProcessBindingsFfi(
    libraryPath == null ? null : DynamicLibrary.open(libraryPath),
  );
  if (bindings.initialize(NativeApi.initializeApiDLData) != 0) {
    throw StateError('dmn_init rejected Dart API DL initialization.');
  }

  return bindings;
}

Pointer<NativeFunction<T>> _symbol<T extends Function>(
  DynamicLibrary? library,
  String name,
  Pointer<NativeFunction<T>> Function() bundled,
) => library == null ? bundled() : library.lookup(name);

final class _InProcessBindingsFfi implements InProcessBindings {
  _InProcessBindingsFfi(DynamicLibrary? library)
    : initialize = _symbol<_Init>(
        library,
        'dmn_init',
        () => Native.addressOf(_init),
      ).asFunction(),
      _protocolVersion = _symbol<_Version>(
        library,
        'dmn_protocol_version',
        () => Native.addressOf(_version),
      ).asFunction(),
      _openHandle = _symbol<_Handle>(
        library,
        'dmn_open',
        () => Native.addressOf(_open),
      ).asFunction(),
      _dispatchFrame = _symbol<_Dispatch>(
        library,
        'dmn_dispatch',
        () => Native.addressOf(_dispatch),
      ).asFunction(),
      _cancelHandle = _symbol<_Handle>(
        library,
        'dmn_cancel',
        () => Native.addressOf(_cancel),
      ).asFunction(),
      _closeHandle = _symbol<_Handle>(
        library,
        'dmn_close',
        () => Native.addressOf(_close),
      ).asFunction();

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
