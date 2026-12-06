part of 'host_default.dart';

/// Invocation identity supplied by checkout dispatch.
abstract interface class HostCall {
  /// The unique invocation identity within this checkout.
  String get invocationId;
}

/// A declared callback requires registered checkout dispatch.
final class UndeclaredHostCallable implements Exception {
  /// Identifies the callable without an invocation context.
  const UndeclaredHostCallable._(this.path);

  /// The callable name.
  final String path;

  /// The affected parameter, when applicable.
  String? get parameterPath => null;

  /// The boundary violation.
  String get reason => 'The callable has no registered invocation context';

  /// Conflicting identities, when applicable.
  List<String> get identities => const [];

  /// Conflicting sources, when applicable.
  List<String> get sourceLocations => const [];

  /// The expected compatibility fingerprint, when applicable.
  String? get expected => null;

  /// The actual compatibility fingerprint, when applicable.
  String? get actual => null;
}

/// Internal executable metadata retained without changing raw functions.
final class HostExecutable {
  const HostExecutable._(this.shape, this.invoke);
  static final _entries = Expando<HostExecutable>();

  /// Finds a binder-produced executable, or rejects a raw function.
  static HostExecutable of(
    ExternalFunction function, {
    Set<String>? hintNames,
  }) => _checkExecutableHints(_declaredExecutable(function), hintNames);

  /// The validated implementation signature.
  final HostCallableShape shape;

  /// Enters the typed handler after binding and conversion.
  final Object? Function(HostCall, List<Object?>) invoke;

  /// Evaluates and converts a default into checkout-owned storage.
  static Object? defaultValue(
    HostParameter<Object?> parameter,
    HostValueConversion conversion,
    String path,
    Map<HostDefault<Object?>, Object?> recipes,
  ) {
    try {
      final marker = parameter.defaultValue;
      if (marker == null) throw StateError('Missing default');
      final value = recipes.putIfAbsent(
        marker,
        () =>
            marker is _RecipeDefault<Object?> ? marker.create() : marker.value,
      );
      return conversion._defaultValue(parameter.type, value);
    } on Object catch (error) {
      throw InvalidHostDeclaration._(
        parameter.name,
        'Default evaluation failed: $error',
        path: path,
      );
    }
  }

  /// Restores the typed absent representation before product assembly.
  static Object? omitted(HostParameter<Object?> parameter, Object? value) =>
      parameter.defaultValue == null &&
          parameter.type.kind == HostTypeKind.omittable
      ? _elementType(parameter.type)._absent()
      : value;

  /// Converts one supplied binding, including variadic element values.
  static Object? argument(
    HostParameter<Object?> parameter,
    Object? value,
    HostValueConversion conversion,
  ) {
    final type = parameter.type;
    final path = parameter.name;
    if (parameter.kind == HostParameterKind.varArgs) {
      final values =
          (value ?? (throw StateError('Missing variadic arguments')))
              as List<Object?>;
      return type._list([
        for (var i = 0; i < values.length; i++)
          _decodeArgument(conversion, type, values[i], '$path[$i]'),
      ]);
    }
    if (parameter.kind == HostParameterKind.varKeywords) {
      return type._mapValues<String>({
        for (final entry
            in ((value ?? (throw StateError('Missing keyword arguments')))
                    as Map<String, Object?>)
                .entries)
          entry.key: _decodeArgument(
            conversion,
            type,
            entry.value,
            '$path.${entry.key}',
          ),
      });
    }
    final supplied = value is HostOptional<Object?> ? value.value : value;
    return _decodeArgument(conversion, type, supplied, path);
  }
}

extension _HostDefaultConversion on HostValueConversion {
  Object? _defaultValue(HostType<Object?> type, Object? value) {
    if (type.kind == HostTypeKind.omittable &&
        type._accepts(value) &&
        value is HostOptional<Object?> &&
        !value.isPresent) {
      return _elementType(type)._absent();
    }
    return decode(type, encode(type, value));
  }
}

final class _UndeclaredHostCallable extends UndeclaredHostCallable {
  const _UndeclaredHostCallable(super.path) : super._();

  @override
  String toString() => 'UndeclaredHostCallable: $path: $reason';
}

Object? _decodeArgument(
  HostValueConversion conversion,
  HostType<Object?> type,
  Object? value,
  String path,
) => conversion.decode(
  type,
  (value ?? (throw StateError('Missing argument'))) as MontyValue,
  path: path,
);

HostExecutable _declaredExecutable(ExternalFunction function) =>
    HostExecutable._entries[function] ??
    (throw InvalidHostDeclaration._(
      function.name,
      'Expected declared callable',
    ));

HostExecutable _checkExecutableHints(
  HostExecutable executable,
  Set<String>? names,
) {
  if (names != null) _validateBindingHints(executable.shape, names);

  return executable;
}
