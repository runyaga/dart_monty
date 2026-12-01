/// Where a session's printed text goes when the caller passes no print
/// callback: the process's own streams on native, the console on the web.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:async';

export 'default_print_stub.dart'
    if (dart.library.io) 'default_print_io.dart'
    if (dart.library.js_interop) 'default_print_web.dart';

/// The sink a session prints through when the caller passes no print
/// callback.
abstract interface class DefaultPrint {
  /// Writes [text] to the named [stream].
  FutureOr<void> write(String stream, String text);
}
