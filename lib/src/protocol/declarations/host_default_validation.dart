part of 'host_default.dart';

bool _isHostValue<T>(Object? value) => value is T;

void _validateDefaultValue(
  HostType<Object?> type,
  Object? value,
  String path,
) {
  if (!type._validation.acceptsValue(value)) {
    throw InvalidHostDeclaration._(
      path,
      'Default has an invalid representation',
    );
  }
  switch ((type._validation.kind, value, type.arguments)) {
    case (HostTypeKind.nullable, final Object nested, [final child]):
      _validateDefaultValue(child, nested, path);
    case (
      HostTypeKind.omittable,
      final HostOptional<Object?> optional,
      [final child],
    ):
      if (optional.isPresent) {
        _validateDefaultValue(child, optional.value, path);
      }
    case (HostTypeKind.union, final HostUnion tagged, _):
      _validateUnionDefault(type.arguments, tagged, path);
    case (HostTypeKind.literal, _, _):
      _validateLiteralDefault(type, value, path);
    default:
      _validateContainerDefault(type, value, path);
  }
}

void _validateUnionDefault(
  List<HostType<Object?>> alternatives,
  HostUnion value,
  String path,
) {
  final index = value.alternative;
  final alternative = index < 0 ? null : alternatives.elementAtOrNull(index);
  if (alternative == null) {
    throw InvalidHostDeclaration._(path, 'Default has an invalid union tag');
  }
  _validateDefaultValue(alternative, value.value, path);
}

void _validateLiteralDefault(
  HostType<Object?> type,
  Object? value,
  String path,
) {
  final base = type.arguments.singleOrNull;
  if (base == null) {
    throw InvalidHostDeclaration._(
      path,
      'Default has an invalid representation',
    );
  }
  _validateDefaultValue(base, value, path);
  final converted = switch ((base.kind, value)) {
    (HostTypeKind.floatValue, final double number) => MontyFloat(number),
    (HostTypeKind.none, _) => const MontyNone(),
    _ => MontyValue.fromDart(value),
  };
  if (!type.literals.contains(converted)) {
    throw InvalidHostDeclaration._(path, 'Default is outside literal values');
  }
}

void _validateContainerDefault(
  HostType<Object?> type,
  Object? value,
  String path,
) {
  switch ((type._validation.kind, value, type.arguments)) {
    case (
      HostTypeKind.list || HostTypeKind.set,
      final Iterable<Object?> items,
      [final child],
    ):
      for (final (index, element) in items.indexed) {
        _validateDefaultValue(child, element, '$path[$index]');
      }
    case (
      HostTypeKind.map,
      final Map<Object?, Object?> entries,
      [final key, final mapped],
    ):
      for (final entry in entries.entries) {
        _validateDefaultValue(key, entry.key, '$path.keys');
        _validateDefaultValue(mapped, entry.value, '$path.values');
      }
    case (HostTypeKind.tuple, final List<Object?> elements, _):
      _validateTupleDefault(type.arguments, elements, path);
    case (HostTypeKind.intValue, final int integer, _):
      _validatePortableInteger(integer, path);
    default:
      break;
  }
}

void _validateTupleDefault(
  List<HostType<Object?>> elements,
  List<Object?> value,
  String path,
) {
  if (elements.length != value.length) {
    throw InvalidHostDeclaration._(path, 'Default has an invalid tuple length');
  }
  for (final (index, element) in elements.indexed) {
    _validateDefaultValue(
      element,
      value.elementAtOrNull(index),
      '$path[$index]',
    );
  }
}

void _validatePortableInteger(int value, String path) {
  if (value < -9007199254740992 || value > 9007199254740992) {
    throw InvalidHostDeclaration._(path, 'Default exceeds portable int range');
  }
}
