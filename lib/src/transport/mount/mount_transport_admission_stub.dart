/// The transport of a platform with no worker channel.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/transport/mount/mount_transport_admission.dart';

/// The admission of a platform that runs no monty worker.
MountTransportAdmission platformMountTransportAdmission(String? transport) =>
    unavailableMountTransportAdmission(transport);
