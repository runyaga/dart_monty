/// A filesystem failure a mount reports to the sandbox.
///
/// The failure carries the Python exception type and message the sandbox
/// reads. The failure text is the type and the message, as the sandbox
/// reads it.
///
/// Internal to the package; nothing here is exported.
library;

import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:meta/meta.dart';

/// A filesystem failure the mount table reports.
@internal
final class MountFailure implements Exception {
  /// Creates a failure of one Python exception type.
  const MountFailure({
    required String excType,
    required String message,
    Map<String, MontyValue> attributes = const {},
  }) : _excType = excType,
       _message = message,
       _attributes = attributes;

  final String _excType;
  final String _message;
  final Map<String, MontyValue> _attributes;

  /// The Python exception type the sandbox reads.
  String get excType => _excType;

  /// The message the sandbox reads.
  String get message => _message;

  /// The structured data the exception carries.
  ///
  /// The attributes name what the failure knows about the path it refused:
  /// the errno, the text of the errno and the path itself.
  Map<String, MontyValue> get attributes => _attributes;

  @override
  String toString() => '$_excType: $_message';
}
