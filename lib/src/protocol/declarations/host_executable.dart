part of 'host_default.dart';

/// Invocation identity supplied by checkout dispatch.
abstract interface class HostCall {
  /// The unique invocation identity within this checkout.
  String get invocationId;

  /// The durable operation identity retained for recovery.
  String get operationId;

  /// The instance or class receiver, or null for free and static calls.
  Object? get receiver;

  /// Registers cooperative cleanup, called immediately after cancellation.
  void onCancel(void Function(Object? reason) hook);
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
  const HostExecutable._(this.shape, this.invoke, [this.receiver]);

  /// The receiver retained by a bound instance method.
  final Object? receiver;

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

/// Checkout invocation context for declared callable and member dispatch.
final class HostInvocation {
  /// Retains declaration provenance on a checkout adapter.
  static void attachAdapter(ExternalFunction adapter, ExternalFunction source) {
    HostExecutable._entries[adapter] = HostExecutable.of(source);
  }

  static final _receiverCheckKey = Object();

  /// Checks a declared wrapper before entering member dispatch.
  static void checkReceiver(Object receiver) {
    final check = Zone.current[_receiverCheckKey] as void Function(Object)?;
    check?.call(receiver);
  }

  /// Attaches receiver identity without changing the implementation shape.
  static void attachReceiver(ExternalFunction function, Object receiver) {
    final executable = HostExecutable.of(function);
    HostExecutable._entries[function] = HostExecutable._(
      executable.shape,
      executable.invoke,
      receiver,
    );
  }

  /// Rejects a declared reference outside its registered checkout.
  static Never unregistered(String path) => throw _UndeclaredHostCallable(path);

  /// Inspects callable metadata without treating a raw reference as declared.
  static HostCallableShape? shapeOf(ExternalFunction function) =>
      HostExecutable._entries[function]?.shape;

  /// Rejects a declared reference absent from the checkout.
  static void checkRegistered(ExternalFunction function, bool registered) {
    if (!registered && shapeOf(function) != null) {
      throw _UndeclaredHostCallable(function.name);
    }
  }

  static final _dispatchKey = Object();
  static final _callableCheckKey = Object();
  static final _callableValidateKey = Object();

  /// Runs wrapper dispatch with the checkout-owned binder.
  static V scope<V>(
    V Function() body,
    Object? Function(
      ExternalFunction,
      List<MontyValue>,
      Map<String, MontyValue>,
    )
    dispatch, {
    required bool Function(ExternalFunction, HostCallableShape) acceptsCallable,
    required void Function(Object)? validateCallable,
    void Function(Object)? validateReceiver,
  }) => runZoned(
    () => ClassTypeDeclarationInternal.withEagerReads(
      body,
      owner: acceptsCallable,
    ),
    zoneValues: {
      _dispatchKey: dispatch,
      _receiverCheckKey: validateReceiver,
      _callableCheckKey: acceptsCallable,
      _callableValidateKey: validateCallable,
    },
  );

  /// Dispatches a declared member only inside its registered checkout.
  static Object? _dispatch(
    ExternalFunction function,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    final callback =
        Zone.current[_dispatchKey]
            as Object? Function(
              ExternalFunction,
              List<MontyValue>,
              Map<String, MontyValue>,
            )?;
    if (callback == null) throw _UndeclaredHostCallable(function.name);
    return callback(function, args, kwargs);
  }
}

/// Validates a callable through the current checkout.
void _validateInvocationCallable(Object reference) {
  final validate =
      Zone.current[HostInvocation._callableValidateKey]
          as void Function(Object)?;
  validate?.call(reference);
}

/// Checks callable identity through the current checkout.
bool _acceptsInvocationCallable(
  ExternalFunction function,
  HostCallableShape shape,
) {
  final check =
      Zone.current[HostInvocation._callableCheckKey]
          as bool Function(ExternalFunction, HostCallableShape)?;
  try {
    return check?.call(function, shape) ?? false;
  } on UndeclaredHostCallable {
    return false;
  }
}
