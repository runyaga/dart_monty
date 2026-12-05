part of 'host_default.dart';

void _checkType<T>(HostType<T> type, String path) {
  if (type.representation != T) {
    throw InvalidHostDeclaration._(
      path,
      'Descriptor representation differs from $T',
    );
  }
}

void _validateParameters(List<HostParameter<Object?>> parameters) {
  final names = <String>{};
  var rank = -1;
  var positionalDefault = false;
  final variadics = <HostParameterKind>{};
  for (final parameter in parameters) {
    final name = parameter.name;
    if (!isValidIdentifier(name) || !names.add(name)) {
      throw InvalidHostDeclaration._(
        name,
        'Invalid or duplicate Python parameter name',
      );
    }
    _validateParameter(parameter);
    final kind = parameter.kind;
    final nextRank = _parameterRank(kind);
    if (nextRank < rank) {
      throw InvalidHostDeclaration._(name, 'Invalid parameter kind order');
    }
    rank = nextRank;
    _checkVariadic(parameter, variadics);
    if (nextRank < 2) {
      positionalDefault = _checkPositionalDefault(parameter, positionalDefault);
    }
  }
}

void _checkVariadic(
  HostParameter<Object?> parameter,
  Set<HostParameterKind> seen,
) {
  final kind = parameter.kind;
  if ((kind == HostParameterKind.varArgs ||
          kind == HostParameterKind.varKeywords) &&
      !seen.add(kind)) {
    throw InvalidHostDeclaration._(
      parameter.name,
      'Repeated variadic parameter',
    );
  }
}

bool _checkPositionalDefault(HostParameter<Object?> parameter, bool preceding) {
  final optional =
      parameter.defaultValue != null ||
      parameter.type.kind == HostTypeKind.omittable;
  if (preceding && !optional) {
    throw InvalidHostDeclaration._(
      parameter.name,
      'Required positional parameter follows a default',
    );
  }

  return optional;
}

Type _typeOf<T>() => T;

void _checkParameter<T>(HostParameter<T> parameter) {
  _checkType(parameter.type, parameter.name);
  if (parameter.kind == HostParameterKind.varArgs ||
      parameter.kind == HostParameterKind.varKeywords) {
    throw InvalidHostDeclaration._(
      parameter.name,
      'Use the typed variadic builder',
    );
  }
}

void _checkNominalIdentity(String name, String codecId, int codecVersion) {
  if (!name.split('.').every(isValidIdentifier)) {
    throw const InvalidHostDeclaration._(
      'nominal',
      'Name must contain valid Python identifiers',
    );
  }
  if (codecId.isEmpty) {
    throw const InvalidHostDeclaration._('codecId', 'Must be nonempty');
  }
  if (codecVersion < 0) {
    throw const InvalidHostDeclaration._('codecVersion', 'Must be nonnegative');
  }
}

int _parameterRank(HostParameterKind kind) => switch (kind) {
  HostParameterKind.positionalOnly => 0,
  HostParameterKind.positionalOrKeyword => 1,
  HostParameterKind.varArgs => 2,
  HostParameterKind.keywordOnly => 3,
  HostParameterKind.varKeywords => 4,
};

void _validateParameter(HostParameter<Object?> parameter) {
  final HostParameter(:name, :defaultValue, :_validation) = parameter;
  final (:representation, :type) = _validation;
  if (type.representation != representation) {
    throw InvalidHostDeclaration._(
      name,
      'Descriptor representation differs from $representation',
    );
  }
  if (defaultValue case final marker?) {
    if (marker._value.representation != type.representation) {
      throw InvalidHostDeclaration._(
        name,
        'Default representation differs from $representation',
      );
    }
    if (!marker.isRecipe) _validateDefaultValue(type, marker.value, name);
  }
}

void _validateNominal<T, P>(
  String name,
  HostType<P> payload,
  HostCodec<T, P> codec,
  String codecId,
  int codecVersion,
) {
  _checkNominalIdentity(name, codecId, codecVersion);
  _checkType(payload, 'payload');
  // Covariant interface tear-offs accept Object? and retain result types.
  final Object encoder = codec.encode;
  final Object decoder = codec.decode;
  if (encoder.runtimeType != _typeOf<P Function(Object?)>() ||
      decoder.runtimeType != _typeOf<T Function(Object?)>()) {
    throw const InvalidHostDeclaration._(
      'codec',
      'Inconsistent codec adapter',
    );
  }
}
