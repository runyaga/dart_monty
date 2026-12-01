/// Mount admission for a resolved native transport.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/transport/mount/mount_transport_admission.dart';

/// Uses the native session selection, defaulting to process pools.
MountTransportAdmission platformMountTransportAdmission(String? transport) =>
    MountTransportAdmission.forTransport(transport ?? 'process');
