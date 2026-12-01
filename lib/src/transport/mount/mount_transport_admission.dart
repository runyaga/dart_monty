/// The transport admission of the mounts a feed carries.
///
/// The selector holds the conditional export; each platform file offers one
/// `platformMountTransportAdmission` factory that names its transport. The
/// shared policy lives here, so an explicit transport is testable without a
/// platform.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:dart_monty/src/protocol/transport_feature_not_yet_supported_exception.dart';
import 'package:meta/meta.dart';

export 'mount_transport_admission_stub.dart'
    if (dart.library.io) 'mount_transport_admission_io.dart'
    if (dart.library.js_interop) 'mount_transport_admission_web.dart';

/// The feature the source mounts need.
const _browserDirectoryMounts = 'browser-directory-mounts';

/// The backends the admission recognizes by transport name.
const _backendsByTransport = <String, MontyBackend>{
  'process': MontyBackend.process,
  'ffi': MontyBackend.ffi,
  'ffiWasm': MontyBackend.ffiWasm,
  'web-worker': MontyBackend.browser,
  'unavailable': MontyBackend.platformDefault,
};

/// Selects the mounts a transport admits before any feed side effect.
///
/// A transport that does not support the mounts of a feed refuses it with
/// [TransportFeatureNotYetSupportedException], before the feed prepares
/// anything.
abstract interface class MountTransportAdmission {
  /// The shared explicit transport policy.
  ///
  /// A transport the admission does not know raises [ArgumentError].
  factory MountTransportAdmission.forTransport(String transport) {
    final backend = _backendsByTransport[transport];
    if (backend == null) {
      throw ArgumentError.value(
        transport,
        'transport',
        'is not a transport the admission knows',
      );
    }

    return _TransportAdmission(backend);
  }

  /// Checks the mounts of one feed.
  ///
  /// [hasSource] names a source mount in the list and [hasNative] a native
  /// one. A list without mounts passes every transport that admits mounts.
  void checkMountList({required bool hasSource, required bool hasNative});
}

/// Creates a refusal for a platform that has no transport.
@internal
MountTransportAdmission unavailableMountTransportAdmission(String? transport) {
  final backend = transport == null
      ? MontyBackend.platformDefault
      : _backendsByTransport[transport];
  if (backend == null) {
    throw ArgumentError.value(
      transport,
      'transport',
      'is not a transport the admission knows',
    );
  }

  return _UnavailableMountTransportAdmission(backend);
}

/// Refuses mounts because the current platform has no transport.
final class _UnavailableMountTransportAdmission
    implements MountTransportAdmission {
  const _UnavailableMountTransportAdmission(this._backend);

  final MontyBackend _backend;

  @override
  void checkMountList({required bool hasSource, required bool hasNative}) =>
      throw unavailableTransportRefusal(
        backend: _backend,
        feature: _browserDirectoryMounts,
      );
}

/// The admission of one named transport.
final class _TransportAdmission implements MountTransportAdmission {
  const _TransportAdmission(this._backend);

  final MontyBackend _backend;

  @override
  void checkMountList({required bool hasSource, required bool hasNative}) {
    switch (_backend) {
      case MontyBackend.process:
      case MontyBackend.ffi:
      case MontyBackend.ffiWasm:
      case MontyBackend.browser:
        // Source and native mounts require separate feed tables.
        if (hasSource && hasNative) _refuse();

        return;
      case MontyBackend.platformDefault:
        _refuse();
    }
  }

  /// Refuses the list with the typed refusal of this transport.
  Never _refuse() => throw TransportFeatureNotYetSupportedException(
    backend: _backend,
    feature: _browserDirectoryMounts,
  );
}
