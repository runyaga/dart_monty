part of 'host_answers.dart';

const _hintBuiltins = {
  'int',
  'float',
  'bool',
  'str',
  'bytes',
  'list',
  'set',
  'dict',
  'tuple',
  'object',
  'type',
  'NoneType',
};

MontyDict _declarationHints(HostCallableShape shape) =>
    const _HostDeclarationHints().hints(shape);

final class _HostDeclarationHints {
  const _HostDeclarationHints();

  MontyDict hints(HostCallableShape shape) => MontyDict([
    for (final parameter in shape.parameters)
      (MontyString(parameter.name), _declarationHint(parameter.type)),
    (const MontyString('return'), _declarationHint(shape.result)),
  ]);
}

extension on _HostDeclarationHints {
  String _hintRoot(String annotation) =>
      annotation.split('[').firstOrNull ?? '';

  MontyValue _declarationHint(HostType<Object?> type) {
    final rendered = _declarationHintText(type);
    final text = rendered == 'None' ? 'NoneType' : rendered;

    return _hintBuiltins.contains(text)
        ? montyStdTypeProxy('type', text)
        : MontyString(switch (text) {
            _ when hostHintBuiltinTypes.contains(text) => "<class '$text'>",
            _ => text,
          });
  }

  String _nominalHint(HostType<Object?> type) => _resolveHintName(
    type.qualifiedName ?? (throw StateError('Missing nominal name')),
  );

  String _resolveHintName(String name) {
    if (hostHintBuiltinTypes.contains(name)) return name;
    switch (name) {
      case 'Any':
      case 'Callable':
      case 'Literal':
      case 'Optional':
        return 'typing.$name';
      case 'Union':
        return "<class 'typing.Union'>";
      case 'EnvironmentError':
      case 'IOError':
        return 'OSError';
    }
    throw ExternalException(
      PythonException.nameError,
      "name '${name.split('.').firstOrNull ?? ''}' is not defined",
    );
  }

  String _declarationHintText(HostType<Object?> type) => switch (type.kind) {
    HostTypeKind.omittable => _declarationHintText(
      hostHintElementType(type),
    ),
    HostTypeKind.nominal => _nominalHint(type),
    HostTypeKind.any => 'typing.Any',
    HostTypeKind.nullable || HostTypeKind.union => _unionHint(type),
    _ => _compositeHintText(type),
  };

  String _compositeHintText(HostType<Object?> type) => switch (type.kind) {
    HostTypeKind.list ||
    HostTypeKind.set ||
    HostTypeKind.map ||
    HostTypeKind.tuple =>
      '${_hintRoot(type.annotation)}[${_genericHintArguments(type)}]',
    HostTypeKind.callable =>
      'typing.Callable[..., '
          '${_callableResultHint(hostHintCallableResult(type))}]',
    HostTypeKind.literal =>
      'typing.Literal[${_uniqueHintLiterals(type.literals).join(', ')}]',
    _ => type.annotation == 'None' ? 'None' : _resolveHintName(type.annotation),
  };

  String _genericHintArguments(HostType<Object?> type) => type.arguments.isEmpty
      ? '()'
      : type.arguments.map(_declarationHintText).join(', ');

  String _callableResultHint(HostType<Object?> type) {
    final text = _declarationHintText(type);

    return switch (text) {
      'None' => 'NoneType',
      "<class 'typing.Union'>" => 'typing.Union',
      _ => text,
    };
  }

  String _unionHint(HostType<Object?> type) {
    final items = <String>[];
    final identities = <Object>[];
    for (final child in hostHintUnionMembers(type)) {
      final text = _declarationHintText(child);
      final identity = _hintIdentity(child);
      if (!items.contains(text) &&
          !identities.any(
            (entry) => const DeepCollectionEquality().equals(entry, identity),
          )) {
        identities.add(identity);
        items.add(text);
      }
    }

    return items.join(' | ');
  }

  Object _hintIdentity(HostType<Object?> type) => switch (type.kind) {
    HostTypeKind.omittable => _hintIdentity(
      hostHintElementType(type),
    ),
    HostTypeKind.nominal => _nominalHint(type),
    HostTypeKind.union || HostTypeKind.nullable => _unionHintIdentity(type),
    HostTypeKind.literal => [
      'Literal',
      {for (final literal in type.literals) hostLiteralIdentity(literal)},
    ],
    HostTypeKind.callable => [
      'Callable',
      _hintIdentity(hostHintCallableResult(type)),
    ],
    _ when type.arguments.isNotEmpty => [
      type.kind,
      ...type.arguments.map(_hintIdentity),
    ],
    _ => _declarationHintText(type),
  };
}

extension on _HostDeclarationHints {
  Object _unionHintIdentity(HostType<Object?> type) {
    final identities = <Object>[];
    for (final child in hostHintUnionMembers(type)) {
      final identity = _hintIdentity(child);
      if (!identities.any(
        (entry) => const DeepCollectionEquality().equals(entry, identity),
      )) {
        identities.add(identity);
      }
    }

    return identities.singleOrNull ?? identities.toSet();
  }

  Iterable<String> _uniqueHintLiterals(List<MontyValue> literals) sync* {
    final seen = <(Type, MontyValue)>{};
    final renderer = _HostAnswersTypeHints();
    for (final literal in literals) {
      final text = renderer.of(literal);
      if (seen.add(hostLiteralIdentity(literal))) yield text;
    }
  }
}
