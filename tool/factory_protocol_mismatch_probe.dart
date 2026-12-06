import 'dart:io';

import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/transport/ffi_channel_factory.dart';
import 'package:dart_monty/src/transport/wasm_channel_factory.dart';

/// Checks a fixture in a process that releases its DLL on exit.
Future<void> main(List<String> args) async {
  final pending = args[1] == 'wasm'
      ? wasmChannelFactory(libraryPath: args[0]).open()
      : ffiChannelFactory().open(workerLocation: args[0]);
  try {
    try {
      await pending.ready;
    } on MontyCrashedError catch (error) {
      if (error.cause == CrashCause.fatal &&
          error.toString().contains('protocol 99')) {
        stdout.writeln('fatal protocol 99');
        return;
      }
      rethrow;
    }
    throw StateError('The factory accepted protocol 99.');
  } finally {
    pending.cancel();
  }
}
