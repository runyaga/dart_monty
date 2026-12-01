import 'package:dart_monty/src/protocol/monty_backend.dart';
import 'package:meta/meta.dart';

/// A capability the selected transport does not support yet.
///
/// The refusal names the transport and the feature, so the caller knows what
/// is missing and which transport to wait for. The message is the text
/// Python reads when the error crosses a host call.
final class TransportFeatureNotYetSupportedException implements Exception {
  /// Creates a refusal for one transport and one feature.
  const TransportFeatureNotYetSupportedException({
    required this.backend,
    required this.feature,
  });

  /// The backend the caller selected.
  final MontyBackend backend;

  /// The feature the transport does not support yet.
  final String feature;

  /// The refusal text that callers and Python read.
  String get message =>
      'Transport ${_transportName(backend)} does not yet support $feature.';

  @override
  String toString() => 'TransportFeatureNotYetSupportedException: $message';
}

/// A refusal on a platform with no transport; its text names `unavailable`.
final class _UnavailableTransportRefusal
    extends TransportFeatureNotYetSupportedException {
  const _UnavailableTransportRefusal({
    required super.backend,
    required super.feature,
  });

  @override
  String get message => 'Transport unavailable does not yet support $feature.';
}

/// Creates a refusal that retains the unavailable transport message.
@internal
TransportFeatureNotYetSupportedException unavailableTransportRefusal({
  required MontyBackend backend,
  required String feature,
}) => _UnavailableTransportRefusal(backend: backend, feature: feature);

String _transportName(MontyBackend backend) => switch (backend) {
  MontyBackend.platformDefault => 'unavailable',
  MontyBackend.process => 'process',
  MontyBackend.browser => 'web-worker',
  MontyBackend.ffi => 'ffi',
  MontyBackend.ffiWasm => 'ffiWasm',
};
