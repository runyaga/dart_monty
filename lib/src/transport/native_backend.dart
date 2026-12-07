/// The backend that runs a native backend selection.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/protocol/monty_backend.dart';

/// The backend that runs [backend] natively, where [ios] selects iOS rules.
///
/// iOS cannot start worker processes: its default is in-process FFI, and an
/// explicit process selection fails before any resource is acquired.
MontyBackend nativeBackend(
  MontyBackend backend, {
  required bool ios,
}) => switch (backend) {
  MontyBackend.platformDefault => ios ? MontyBackend.ffi : MontyBackend.process,
  MontyBackend.process when ios => throw MontyBackendException(
    backend,
    'iOS cannot start worker processes. Use MontyBackend.ffi or the default.',
  ),
  _ => backend,
};
