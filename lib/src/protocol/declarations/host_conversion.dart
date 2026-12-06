part of 'host_default.dart';

/// Internal descriptor conversion for adapters before handler entry.
final class HostValueConversion {
  /// Uses checkout membership and receiver checks without invoking references.
  const HostValueConversion({required this.acceptsCallable})
    : validateCallable = null,
      _allowCoercion = true,
      _readRawWrappers = false;

  /// Retains checkout reference validation and wrapper conversion policy.
  HostValueConversion.checked(
    HostValueConversion context, {
    required this.validateCallable,
    required bool allowCoercion,
    required bool readRawWrappers,
  }) : acceptsCallable = context.acceptsCallable,
       _allowCoercion = allowCoercion,
       _readRawWrappers = readRawWrappers;

  static final _wrapperReads = Expando<Iterable<Object?> Function(Object)>();
  static final _wrapperChecks = Expando<void Function(Object)>();

  final bool _allowCoercion;
  final bool _readRawWrappers;

  /// Validates a reference against its declared shape and checkout receiver.
  final bool Function(ExternalFunction, HostCallableShape) acceptsCallable;

  /// Validates raw and declared references against checkout slots.
  final void Function(Object)? validateCallable;

  /// Checks and encodes a host result through its descriptor.
  MontyValue encode<T>(
    HostType<T> type,
    T value, {
    String path = '',
  }) {
    try {
      return _encode(type, value, 'result', this);
    } on _ConversionFailure catch (error) {
      throw HostCallbackContractError._(path, error.path, error.toString());
    }
  }
}

/// Attaches checkout receiver validation to [conversion]'s wrapper reads.
void readHostWrappersWith(
  HostValueConversion conversion,
  Iterable<Object?> Function(Object) read, {
  required void Function(Object) validateReceiver,
}) {
  HostValueConversion._wrapperReads[conversion.acceptsCallable] = read;
  HostValueConversion._wrapperChecks[conversion.acceptsCallable] =
      validateReceiver;
}

/// Reads eager wrapper children within the caller's invocation scope.
Iterable<Object?> hostWrapperChildren(Object value) => switch (value) {
  final ClassInstance<Object> wrapper => [
    wrapper.classType,
    ...wrapper.eagerAttributes(cache: true).values,
  ],
  final ClassType<Object> wrapper =>
    wrapper.eagerAttributes(cache: true).values,
  _ => const [],
};

extension _HostValueDecoding on HostValueConversion {
  /// Converts a complete argument before an adapter enters its handler.
  T decode<T>(HostType<T> type, MontyValue value, {String path = 'value'}) {
    try {
      return _decode(type, value, path, this) as T;
    } on _ConversionFailure catch (error) {
      // Divergence: C-19: A declared parameter rejects a value of the wrong type with TypeError before the handler runs, where upstream passes the arguments to the host unchecked (upstream crates/monty/src/types/ext_function.rs:73 at 1.5.0)
      throw ExternalException(PythonException.typeError, error.toString());
    }
  }
}

HostType<Object?> _typeArgument(HostType<Object?> type, int index) =>
    type.arguments.elementAtOrNull(index) ??
    (throw StateError('Missing type argument'));

abstract class _HostConversionType<T> {
  const _HostConversionType();

  bool _accepts(Object? value) => value is T;

  List<T> _list(Iterable<Object?> values) => values.cast<T>().toList();
  Set<T> _set(Iterable<Object?> values) => values.cast<T>().toSet();
  HostOptional<T> _absent() => HostOptional<T>.absent();
  HostOptional<T> _present(Object? value) =>
      HostOptional<T>.present(value as T);
  Map<K, T> _mapValues<K>(Map<K, Object?> values) => values.cast<K, T>();
  Map<T, Object?> _mapKeys(
    Map<Object?, Object?> values,
    HostType<Object?> valueType,
  ) => valueType._mapValues<T>(values.cast<T, Object?>());
}

final class _ConversionFailure implements Exception {
  const _ConversionFailure(this.path, this.annotation);
  final String path;
  final String annotation;
  @override
  String toString() => '$path: expected $annotation';
}

Never _conversionFailure(String path, HostType<Object?> type) =>
    throw _ConversionFailure(path, type.annotation);

Object? _decode(
  HostType<Object?> type,
  MontyValue value,
  String path,
  HostValueConversion context,
) {
  return switch (type.kind) {
    HostTypeKind.nullable =>
      value is MontyNone
          ? null
          : _decode(_elementType(type), value, path, context),
    HostTypeKind.omittable => _elementType(
      type,
    )._present(_decode(_elementType(type), value, path, context)),
    HostTypeKind.literal => _decodeLiteral(type, value, path, context),
    HostTypeKind.union => _decodeUnion(type, value, path, context),
    HostTypeKind.nominal => _decodeNominal(type, value, path, context),
    _ => _decodeContainer(type, value, path, context),
  };
}

Object? _decodeContainer(
  HostType<Object?> type,
  MontyValue value,
  String path,
  HostValueConversion context,
) => switch ((type.kind, value)) {
  (HostTypeKind.list, MontyList(:final items)) => _elementType(
    type,
  )._list(_decodeItems(type, items, path, context)),
  (HostTypeKind.set, MontySet(:final items)) => _decodeSet(
    type,
    items,
    path,
    context,
  ),
  (HostTypeKind.tuple, MontyTuple(:final items)) => _decodeTuple(
    type,
    items,
    path,
    context,
  ),
  (HostTypeKind.map, MontyDict(:final pairs)) => _decodeMap(
    type,
    pairs,
    path,
    context,
  ),
  _ => _decodeScalar(type, value, path, context),
};

List<Object?> _decodeItems(
  HostType<Object?> type,
  List<MontyValue> items,
  String path,
  HostValueConversion context,
) => [
  for (var i = 0; i < items.length; i++)
    _decode(_elementType(type), items[i], '$path[$i]', context),
];

List<Object?> _decodeTuple(
  HostType<Object?> type,
  List<MontyValue> items,
  String path,
  HostValueConversion context,
) {
  if (items.length != type.arguments.length) _conversionFailure(path, type);
  return List<Object?>.unmodifiable([
    for (var i = 0; i < items.length; i++)
      _decode(_typeArgument(type, i), items[i], '$path[$i]', context),
  ]);
}

Set<Object?> _decodeSet(
  HostType<Object?> type,
  List<MontyValue> items,
  String path,
  HostValueConversion context,
) {
  final normalized = items.toSet().toList();
  final result = <Object?>{};
  for (var i = 0; i < normalized.length; i++) {
    final elementPath = '$path[$i]';
    final element = _decode(
      _elementType(type),
      normalized[i],
      elementPath,
      context,
    );
    if (!result.add(element)) {
      throw _ConversionFailure(elementPath, 'distinct converted set element');
    }
  }
  return _elementType(type)._set(result);
}

Map<Object?, Object?> _decodeMap(
  HostType<Object?> type,
  List<(MontyValue, MontyValue)> pairs,
  String path,
  HostValueConversion context,
) {
  final normalized = <MontyValue, MontyValue>{for (final (k, v) in pairs) k: v};
  final result = <Object?, Object?>{};
  var i = 0;
  for (final entry in normalized.entries) {
    final key = _decode(
      _typeArgument(type, 0),
      entry.key,
      '$path.keys[$i]',
      context,
    );
    if (result.containsKey(key)) {
      throw _ConversionFailure('$path.keys[$i]', 'distinct converted map key');
    }
    result[key] = _decode(
      _typeArgument(type, 1),
      entry.value,
      '$path.values[$i]',
      context,
    );
    i++;
  }
  return _typeArgument(type, 0)._mapKeys(result, _typeArgument(type, 1));
}

Object? _decodeScalar(
  HostType<Object?> type,
  MontyValue input,
  String path,
  HostValueConversion context,
) => switch ((type.kind, input)) {
  (HostTypeKind.any, _) => _validateAny(input, context),
  (HostTypeKind.none, MontyNone()) => (),
  (HostTypeKind.boolean, MontyBool(value: final Object scalar)) ||
  (HostTypeKind.string, MontyString(value: final Object scalar)) ||
  (HostTypeKind.bytes, MontyBytes(value: final Object scalar)) => scalar,
  (HostTypeKind.callable, final ExternalFunction reference)
      when context.acceptsCallable(
        reference,
        type.callableShape ?? (throw StateError('Missing callable shape')),
      ) =>
    reference,
  _ => _decodeNumber(type, input, path, context),
};

Object _decodeNumber(
  HostType<Object?> type,
  MontyValue value,
  String path,
  HostValueConversion context,
) {
  if (!context._allowCoercion && !_exactKind(type, value)) {
    _conversionFailure(path, type);
  }
  if (type.kind == HostTypeKind.floatValue && value is MontyFloat) {
    return value.value;
  }
  final integer = _integerValue(type, value, path);
  return switch (type.kind) {
    HostTypeKind.bigInt => integer,
    HostTypeKind.intValue when integer.abs() <= (BigInt.one << 53) =>
      integer.toInt(),
    HostTypeKind.floatValue when integer.toDouble().isFinite =>
      integer.toDouble(),
    _ => _conversionFailure(path, type),
  };
}

BigInt _integerValue(HostType<Object?> type, MontyValue input, String path) =>
    switch (input) {
      MontyInt(:final value) => BigInt.from(value),
      MontyBigInt(:final value) => value,
      MontyBool(:final value) => BigInt.from(value ? 1 : 0),
      _ => _conversionFailure(path, type),
    };

Object? _decodeLiteral(
  HostType<Object?> type,
  MontyValue value,
  String path,
  HostValueConversion context,
) {
  if (!type.literals.any(
    (literal) => hostLiteralIdentity(literal) == hostLiteralIdentity(value),
  )) {
    _conversionFailure(path, type);
  }
  return _decode(_elementType(type), value, path, context);
}

/// Literal equality uses Python types and values, with one integer type.
(Type, MontyValue) hostLiteralIdentity(MontyValue literal) => (
  literal is MontyBigInt ? MontyInt : literal.runtimeType,
  literal,
);

HostUnion _decodeUnion(
  HostType<Object?> type,
  MontyValue value,
  String path,
  HostValueConversion context,
) {
  return _UnionDecoder(type, value, path, context).decode();
}

final class _UnionDecoder {
  _UnionDecoder(this.type, this.value, this.path, this.context);

  final HostType<Object?> type;
  final MontyValue value;
  final String path;
  final HostValueConversion context;
  _ConversionFailure? _nestedFailure;

  HostUnion decode() {
    final exact = _attempt(_exactConversion(context), exact: true);
    if (exact != null) return exact;
    if (context._allowCoercion) {
      final coerced = _attempt(context, exact: false);
      if (coerced != null) return coerced;
    }
    final failure = _nestedFailure;
    if (failure != null) throw failure;
    _conversionFailure(path, type);
  }

  HostUnion? _attempt(HostValueConversion attempt, {required bool exact}) {
    for (var i = 0; i < type.arguments.length; i++) {
      if (exact && !_exactKind(_typeArgument(type, i), value)) continue;
      try {
        return HostUnion(
          i,
          _decode(_typeArgument(type, i), value, path, attempt),
        );
      } on _ConversionFailure catch (error) {
        if (error.path != path) _nestedFailure ??= error;
      }
    }
    return null;
  }
}

bool _exactKind(HostType<Object?> type, MontyValue value) {
  if (type.kind == HostTypeKind.any) return false;
  if (type.kind == HostTypeKind.union) {
    return type.arguments.any((alternative) => _exactKind(alternative, value));
  }
  if ({
    HostTypeKind.literal,
    HostTypeKind.nullable,
    HostTypeKind.omittable,
  }.contains(type.kind)) {
    return _exactKind(_elementType(type), value);
  }
  return switch (value) {
    MontyBool() => type.kind == HostTypeKind.boolean,
    MontyInt() =>
      type.kind == HostTypeKind.intValue || type.kind == HostTypeKind.bigInt,
    MontyBigInt() => type.kind == HostTypeKind.bigInt,
    MontyFloat() => type.kind == HostTypeKind.floatValue,
    _ => true,
  };
}

Object? _decodeNominal(
  HostType<Object?> type,
  MontyValue value,
  String path,
  HostValueConversion context,
) {
  if (value is ClassInstance<Object>) {
    return _decodeClassInstance(type, value, path, context);
  }
  final payload = _nominalPayload(type, value, path);
  final decoded = _decode(
    _elementType(type),
    payload,
    '$path.payload',
    context,
  );
  return (type as _NominalType<Object?, Object?>).codec.decode(decoded);
}

MontyValue _encode(
  HostType<Object?> type,
  Object? value,
  String path,
  HostValueConversion context,
) {
  if (!type._accepts(value)) _conversionFailure(path, type);
  return switch (type.kind) {
    HostTypeKind.nullable =>
      value == null
          ? const MontyNone()
          : _encode(_elementType(type), value, path, context),
    HostTypeKind.omittable => _encodeOptional(type, value, path, context),
    HostTypeKind.literal => _encodeLiteral(type, value, path, context),
    HostTypeKind.union => _encodeUnion(type, value, path, context),
    HostTypeKind.nominal => _encodeNominal(type, value, path, context),
    _ => _encodeContainer(type, value, path, context),
  };
}

MontyValue _encodeContainer(
  HostType<Object?> type,
  Object? input,
  String path,
  HostValueConversion context,
) => switch ((type.kind, input)) {
  (HostTypeKind.list, final List<Object?> value) => MontyList(
    _encodeItems(type, value, path, context),
  ),
  (HostTypeKind.set, final Set<Object?> value) => _encodeSet(
    type,
    value,
    path,
    context,
  ),
  (HostTypeKind.tuple, final List<Object?> value) => _encodeTuple(
    type,
    value,
    path,
    context,
  ),
  (HostTypeKind.map, final Map<Object?, Object?> value) => _encodeMap(
    type,
    value,
    path,
    context,
  ),
  _ => _encodeScalar(type, input, path, context),
};

List<MontyValue> _encodeItems(
  HostType<Object?> type,
  List<Object?> items,
  String path,
  HostValueConversion context,
) => [
  for (var i = 0; i < items.length; i++)
    _encode(_elementType(type), items[i], '$path[$i]', context),
];

MontySet _encodeSet(
  HostType<Object?> type,
  Set<Object?> value,
  String path,
  HostValueConversion context,
) {
  final items = _encodeItems(type, value.toList(), path, context);
  final distinct = <MontyValue>{};
  for (var i = 0; i < items.length; i++) {
    if (!distinct.add(items[i])) {
      throw _ConversionFailure('$path[$i]', 'distinct encoded set element');
    }
  }
  return MontySet(items);
}

MontyTuple _encodeTuple(
  HostType<Object?> type,
  List<Object?> items,
  String path,
  HostValueConversion context,
) {
  if (items.length != type.arguments.length) _conversionFailure(path, type);
  return MontyTuple([
    for (var i = 0; i < items.length; i++)
      _encode(_typeArgument(type, i), items[i], '$path[$i]', context),
  ]);
}

MontyDict _encodeMap(
  HostType<Object?> type,
  Map<Object?, Object?> value,
  String path,
  HostValueConversion context,
) {
  final pairs = <MontyValue, MontyValue>{};
  var i = 0;
  for (final entry in value.entries) {
    final key = _encode(
      _typeArgument(type, 0),
      entry.key,
      '$path.keys[$i]',
      context,
    );
    if (pairs.containsKey(key)) {
      throw _ConversionFailure('$path.keys[$i]', 'distinct encoded map key');
    }
    pairs[key] = _encode(
      _typeArgument(type, 1),
      entry.value,
      '$path.values[$i]',
      context,
    );
    i++;
  }
  return MontyDict([
    for (final entry in pairs.entries) (entry.key, entry.value),
  ]);
}

MontyValue _encodeScalar(
  HostType<Object?> type,
  Object? input,
  String path,
  HostValueConversion context,
) => switch ((type.kind, input)) {
  (HostTypeKind.any, final MontyValue value) => _validateAny(value, context),
  (HostTypeKind.none, ()) => const MontyNone(),
  (HostTypeKind.boolean, final bool value) => MontyBool(value),
  (HostTypeKind.string, final String value) => MontyString(value),
  (HostTypeKind.bytes, final Uint8List value) => MontyBytes(value),
  (HostTypeKind.callable, final ExternalFunction reference)
      when context.acceptsCallable(
        reference,
        type.callableShape ?? (throw StateError('Missing callable shape')),
      ) =>
    reference,
  _ => _encodeNumber(type, input, path),
};

MontyValue _encodeNumber(HostType<Object?> type, Object? input, String path) =>
    switch ((type.kind, input)) {
      (HostTypeKind.intValue, final int value)
          when BigInt.from(value).abs() <= (BigInt.one << 53) =>
        MontyInt(value),
      (HostTypeKind.bigInt, final BigInt value) => MontyBigInt(value),
      (HostTypeKind.floatValue, final double value) => MontyFloat(value),
      _ => _conversionFailure(path, type),
    };

MontyValue _encodeOptional(
  HostType<Object?> type,
  Object? value,
  String path,
  HostValueConversion context,
) {
  if (value is! HostOptional<Object?> || !value.isPresent) {
    _conversionFailure(path, type);
  }
  return _encode(_elementType(type), value.value, path, context);
}

MontyValue _encodeLiteral(
  HostType<Object?> type,
  Object? value,
  String path,
  HostValueConversion context,
) {
  final encoded = _encode(_elementType(type), value, path, context);
  if (!type.literals.contains(encoded)) _conversionFailure(path, type);
  return encoded;
}

MontyValue _encodeUnion(
  HostType<Object?> type,
  Object? value,
  String path,
  HostValueConversion context,
) {
  if (value is! HostUnion) _conversionFailure(path, type);
  if (value.alternative < 0 || value.alternative >= type.arguments.length) {
    _conversionFailure(path, type);
  }
  return _encode(
    _typeArgument(type, value.alternative),
    value.value,
    path,
    context,
  );
}

MontyValue _encodeNominal(
  HostType<Object?> type,
  Object? value,
  String path,
  HostValueConversion context,
) {
  final payload = (type as _NominalType<Object?, Object?>).codec.encode(value);
  return MontyDict([
    (
      const MontyString('__host_type__'),
      MontyString(
        type.qualifiedName ?? (throw StateError('Missing qualifiedName')),
      ),
    ),
    (
      const MontyString('__codec_id__'),
      MontyString(type.codecId ?? (throw StateError('Missing codecId'))),
    ),
    (
      const MontyString('__codec_version__'),
      MontyInt(type.codecVersion ?? (throw StateError('Missing codecVersion'))),
    ),
    (
      const MontyString('payload'),
      _encode(_elementType(type), payload, '$path.payload', context),
    ),
  ]);
}

/// Reads the sole element descriptor for conversion and hint rendering.
const HostType<Object?> Function(HostType<Object?>) hostHintElementType =
    _elementType;

HostType<Object?> _elementType(HostType<Object?> type) =>
    switch (type.arguments) {
      [final element] => element,
      _ => throw StateError('Expected one descriptor argument'),
    };

MontyValue _validateAny(MontyValue value, HostValueConversion context) =>
    ClassTypeDeclarationInternal.withEagerReads(
      () {
        visitHostValues(value, (current) {
          if (_isCallableReference(current)) {
            context.validateCallable?.call(current);
          }
        }, wrapperChildren: (wrapper) => _anyWrapperChildren(wrapper, context));
        return value;
      },
      owner: identical(context.acceptsCallable, _acceptsInvocationCallable)
          ? Zone.current[HostInvocation._callableCheckKey]
          : context.acceptsCallable,
    );

Iterable<Object?> _anyWrapperChildren(
  Object value,
  HostValueConversion context,
) {
  if (!context._readRawWrappers && _rawWrapper(value)) return const [];
  return _wrapperReader(context)?.call(value) ?? hostWrapperChildren(value);
}

bool _isCallableReference(Object value) => switch (value) {
  ExternalFunction() || BoundMethod() => true,
  _ => false,
};

Iterable<Object?> Function(Object)? _wrapperReader(
  HostValueConversion context,
) {
  final checkout = Zone.current[HostInvocation._callableCheckKey] as Object?;
  return HostValueConversion._wrapperReads[context.acceptsCallable] ??
      HostValueConversion._wrapperReads[checkout ?? context.acceptsCallable];
}

bool _rawWrapper(Object value) =>
    (value is ClassInstance || value is ClassType) &&
    !isDeclaredHostWrapper(value);

Object _decodeClassInstance(
  HostType<Object?> type,
  ClassInstance<Object> value,
  String path,
  HostValueConversion context,
) {
  final check =
      HostValueConversion._wrapperChecks[context.acceptsCallable] ??
      HostInvocation.checkReceiver;
  check(value.classType);
  final declared = value.classType.value.type;
  if (!HostClassDeclaration.sameClassResult(declared, type) ||
      !type._accepts(value.value)) {
    _conversionFailure(path, type);
  }
  return value.value;
}

final _memberConversion = HostValueConversion.checked(
  const HostValueConversion(acceptsCallable: _acceptsInvocationCallable),
  validateCallable: _validateInvocationCallable,
  allowCoercion: true,
  readRawWrappers: true,
);

HostValueConversion _exactConversion(HostValueConversion context) =>
    HostValueConversion.checked(
      context,
      validateCallable: context.validateCallable,
      allowCoercion: false,
      readRawWrappers: context._readRawWrappers,
    );

MontyValue _nominalPayload(
  HostType<Object?> type,
  MontyValue value,
  String path,
) {
  if (value is! MontyDict) _conversionFailure(path, type);
  final fields = <MontyValue, MontyValue>{
    for (final (k, v) in value.pairs) k: v,
  };
  _checkNominalFields(type, fields, path);
  final payload = fields[const MontyString('payload')];
  if (payload == null) _conversionFailure('$path.payload', type);
  return payload;
}

void _checkNominalFields(
  HostType<Object?> type,
  Map<MontyValue, MontyValue> fields,
  String path,
) {
  final version = fields[const MontyString('__codec_version__')];
  if (fields[const MontyString('__host_type__')] !=
          MontyString(
            type.qualifiedName ?? (throw StateError('Missing qualifiedName')),
          ) ||
      fields[const MontyString('__codec_id__')] !=
          MontyString(type.codecId ?? (throw StateError('Missing codecId'))) ||
      version is! MontyInt ||
      version.value != type.codecVersion) {
    _conversionFailure(path, type);
  }
}
