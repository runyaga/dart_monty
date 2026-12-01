import 'package:dart_monty/src/transport/channel_factory.dart';

export 'ffi_channel_factory_stub.dart'
    if (dart.library.ffi) 'ffi_channel_factory_ffi.dart';

/// Starts in-process interpreters without acquiring an unselected backend.
abstract interface class FfiChannelFactory implements ChannelFactory {}
