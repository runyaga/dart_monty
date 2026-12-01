import 'package:dart_monty/src/transport/in_process_bindings.dart';

/// Refuses native bindings on platforms without FFI.
InProcessBindings createInProcessBindings({required String? libraryPath}) =>
    throw UnsupportedError(
      'In-process worker bindings require FFI: ${libraryPath ?? 'bundled'}.',
    );
