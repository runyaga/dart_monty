/// The default print sink where there is neither `dart:io` nor a browser.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/transport/default_print.dart' show DefaultPrint;

final class _DefaultPrintStub implements DefaultPrint {
  const _DefaultPrintStub();

  /// Always throws [UnsupportedError]: this platform has no worker channel,
  /// so no session can print here.
  @override
  void write(String stream, String text) => throw UnsupportedError(
    'no default print sink on this platform ($stream, ${text.length} '
    'characters)',
  );
}

/// The sink for platforms with no worker channel.
DefaultPrint platformDefaultPrint() => const _DefaultPrintStub();
