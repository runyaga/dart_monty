/// The browser default print sink uses the console.
library;

import 'dart:js_interop';

import 'package:dart_monty/src/transport/default_print.dart' show DefaultPrint;

final class _DefaultPrintWeb implements DefaultPrint {
  const _DefaultPrintWeb();

  /// Writes [text] with `console.error` when [stream] is `stderr`, else with
  /// `console.log`.
  // Divergence: C-8: Browser print fragments use separate console entries because browsers have no process streams (upstream crates/monty-python/src/print_target.rs:195 at 1.5.0)
  @override
  void write(String stream, String text) {
    if (stream == 'stderr') {
      _consoleError(text.toJS);
    } else {
      _consoleLog(text.toJS);
    }
  }
}

/// The browser default print sink.
DefaultPrint platformDefaultPrint() => const _DefaultPrintWeb();

@JS('console.log')
external void _consoleLog(JSString text);

@JS('console.error')
external void _consoleError(JSString text);
