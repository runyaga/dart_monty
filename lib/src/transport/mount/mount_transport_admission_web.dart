/// The browser transport: one Web Worker per session.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/transport/mount/mount_transport_admission.dart';

/// The admission of the browser platform, which runs monty on a web worker.
MountTransportAdmission platformMountTransportAdmission(String? _) =>
    MountTransportAdmission.forTransport('web-worker');
