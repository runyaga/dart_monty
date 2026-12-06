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
  _checkNominalHintName(name);
  if (codecId.isEmpty) {
    throw const InvalidHostDeclaration._('codecId', 'Must be nonempty');
  }
  if (codecVersion < 0) {
    throw const InvalidHostDeclaration._('codecVersion', 'Must be nonnegative');
  }
}

void _checkNominalHintName(String name) {
  if (!isValidIdentifier(name) ||
      _hintBuiltinFunctions.contains(name) ||
      {
        'Ellipsis',
        'NotImplemented',
        '__debug__',
        'NoneType',
        'overload',
      }.contains(name)) {
    throw InvalidHostDeclaration._(name, 'Unsupported annotation: $name');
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

/// CPython builtin names are separate from the bridge-supported types.
const hostHintBuiltinTypes = {
  'ArithmeticError',
  'AssertionError',
  'AttributeError',
  'BaseException',
  'BaseExceptionGroup',
  'BlockingIOError',
  'BrokenPipeError',
  'BufferError',
  'BytesWarning',
  'ChildProcessError',
  'ConnectionAbortedError',
  'ConnectionError',
  'ConnectionRefusedError',
  'ConnectionResetError',
  'DeprecationWarning',
  'EOFError',
  'EncodingWarning',
  'Exception',
  'ExceptionGroup',
  'FileExistsError',
  'FileNotFoundError',
  'FloatingPointError',
  'FutureWarning',
  'GeneratorExit',
  'ImportError',
  'ImportWarning',
  'IndentationError',
  'IndexError',
  'InterruptedError',
  'IsADirectoryError',
  'KeyError',
  'KeyboardInterrupt',
  'LookupError',
  'MemoryError',
  'ModuleNotFoundError',
  'NameError',
  'NotADirectoryError',
  'NotImplementedError',
  'OSError',
  'OverflowError',
  'PendingDeprecationWarning',
  'PermissionError',
  'ProcessLookupError',
  'PythonFinalizationError',
  'RecursionError',
  'ReferenceError',
  'ResourceWarning',
  'RuntimeError',
  'RuntimeWarning',
  'StopAsyncIteration',
  'StopIteration',
  'SyntaxError',
  'SyntaxWarning',
  'SystemError',
  'SystemExit',
  'TabError',
  'TimeoutError',
  'TypeError',
  'UnboundLocalError',
  'UnicodeDecodeError',
  'UnicodeEncodeError',
  'UnicodeError',
  'UnicodeTranslateError',
  'UnicodeWarning',
  'UserWarning',
  'ValueError',
  'Warning',
  'ZeroDivisionError',
  'bool',
  'bytearray',
  'bytes',
  'classmethod',
  'complex',
  'dict',
  'enumerate',
  'filter',
  'float',
  'frozenset',
  'int',
  'list',
  'map',
  'memoryview',
  'object',
  'property',
  'range',
  'reversed',
  'set',
  'slice',
  'staticmethod',
  'str',
  'super',
  'tuple',
  'type',
  'zip',
};

const _hintBuiltinFunctions = {
  '__build_class__',
  '__import__',
  'abs',
  'aiter',
  'all',
  'anext',
  'any',
  'ascii',
  'bin',
  'breakpoint',
  'callable',
  'chr',
  'compile',
  'delattr',
  'dir',
  'divmod',
  'eval',
  'exec',
  'format',
  'getattr',
  'globals',
  'hasattr',
  'hash',
  'hex',
  'id',
  'input',
  'isinstance',
  'issubclass',
  'iter',
  'len',
  'locals',
  'max',
  'min',
  'next',
  'oct',
  'open',
  'ord',
  'pow',
  'print',
  'repr',
  'round',
  'setattr',
  'sorted',
  'sum',
  'vars',
};

const _hintTypingNames = {'Any', 'Callable', 'Literal', 'Optional', 'Union'};

/// Nominal names resolve at freeze because a class may be declared later.
void _validateHintAnnotation(HostType<Object?> type) {
  type.literals.forEach(_validateHintLiteral);
  _validateCompositeHintAnnotation(type);
}

void _validateHintLiteral(MontyValue literal) {
  if (literal case MontyBigInt(:final value)) {
    if (value.abs().toString().length > 4300) {
      throw const InvalidHostDeclaration._(
        'literal',
        'Integer literal annotations exceed the limit of 4300 decimal digits',
      );
    }
  }
}

void _validateCompositeHintAnnotation(HostType<Object?> type) {
  if (type.kind == HostTypeKind.nominal) return;
  if (type.kind == HostTypeKind.callable) {
    final result = hostHintCallableResult(type);
    _validateHintAnnotation(result);

    return;
  }
  _hintUnionMembersForValidation(type).forEach(_validateHintAnnotation);
  if (type.kind != HostTypeKind.union && type.kind != HostTypeKind.nullable) {
    return;
  }
  _validateHintUnionAnnotation(type);
}

void _validateHintUnionAnnotation(HostType<Object?> type) {
  final members = hostHintUnionMembers(type).toList();
  if (members.length > 1 &&
      (members.any(
            (child) =>
                child.annotation == 'Literal' || child.annotation == 'Optional',
          ) ||
          (members.elementAtOrNull(0)?.kind == HostTypeKind.none &&
              members.elementAtOrNull(1)?.kind == HostTypeKind.none))) {
    throw InvalidHostDeclaration._(
      type.annotation,
      'Unsupported annotation: ${type.annotation}',
    );
  }
}

/// Flattens union members in the emitted annotation without parentheses.
Iterable<HostType<Object?>> hostHintUnionMembers(HostType<Object?> type) sync* {
  if (type.kind == HostTypeKind.omittable) {
    yield* hostHintUnionMembers(_elementType(type));
  } else if (type.kind == HostTypeKind.union ||
      type.kind == HostTypeKind.nullable) {
    for (final child in type.arguments) {
      yield* hostHintUnionMembers(child);
    }
    if (type.kind == HostTypeKind.nullable) yield HostTypes.none;
  } else {
    yield type;
  }
}

void _validateBindingHints(HostCallableShape shape, Set<String> names) {
  for (final type in [
    for (final parameter in shape.parameters) parameter.type,
    shape.result,
  ]) {
    _validateBindingHint(type, names, type.annotation);
  }
  for (final overload in shape.overloads) {
    _validateBindingHints(overload, names);
  }
}

void _validateBindingHint(
  HostType<Object?> type,
  Set<String> names,
  String annotation,
) {
  final root =
      (type.annotation.split('[').firstOrNull ?? '').split(' | ').firstOrNull ??
      '';
  if (type.kind == HostTypeKind.nominal) {
    _validateNominalBindingHint(root, names, annotation);

    return;
  }
  _validateHintShadowing(type, root, names, annotation);
  _validateChildBindingHints(type, names, annotation);
}

void _validateChildBindingHints(
  HostType<Object?> type,
  Set<String> names,
  String annotation,
) {
  if (type.kind == HostTypeKind.callable) {
    _validateBindingHint(hostHintCallableResult(type), names, annotation);
  } else if (type.kind != HostTypeKind.literal) {
    for (final child in type.arguments) {
      _validateBindingHint(child, names, annotation);
    }
  }
}

Iterable<HostType<Object?>> _hintUnionMembersForValidation(
  HostType<Object?> type,
) => type.kind == HostTypeKind.union || type.kind == HostTypeKind.nullable
    ? hostHintUnionMembers(type)
    : type.arguments;

/// Reads the result descriptor for validation and hint rendering.
HostType<Object?> hostHintCallableResult(HostType<Object?> type) =>
    (type.callableShape ?? (throw StateError('Missing callable shape'))).result;

void _validateNominalBindingHint(
  String root,
  Set<String> names,
  String annotation,
) {
  if ((!hostHintBuiltinTypes.contains(root) &&
          !_hintTypingNames.contains(root) &&
          root != 'IOError' &&
          root != 'EnvironmentError') ||
      names.contains(root)) {
    throw InvalidHostDeclaration._(
      annotation,
      'Unresolved or shadowed annotation: $annotation',
    );
  }
}

void _validateHintShadowing(
  HostType<Object?> type,
  String root,
  Set<String> names,
  String annotation,
) {
  if (names.contains(root) ||
      (type.kind == HostTypeKind.literal &&
          names.contains('float') &&
          type.literals.any(
            (literal) => literal is MontyFloat && !literal.value.isFinite,
          ))) {
    throw InvalidHostDeclaration._(
      annotation,
      'Shadowed annotation: $annotation',
    );
  }
}
