/// Mount admission for a resolved native transport.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:io';

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/transport/mount/mount_transport_admission.dart';
import 'package:dart_monty/src/transport/native_backend.dart';

/// Uses the native session selection, defaulting to the platform's backend.
MountTransportAdmission platformMountTransportAdmission(String? transport) =>
    MountTransportAdmission.forTransport(transport ?? _defaultTransport);

/// The transport name of the platform's default backend.
final String _defaultTransport = nativeBackend(
  MontyBackend.platformDefault,
  ios: Platform.isIOS,
).name;
