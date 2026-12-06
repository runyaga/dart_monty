import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/declarations/host_optional.dart';
import 'package:dart_monty/src/protocol/monty_snapshot.dart';
import 'package:dart_monty/src/protocol/python_exception.g.dart';
import 'package:dart_monty/src/protocol/python_rules.dart';
import 'package:dart_monty/src/protocol/values/double_text.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';

part 'host_executable.dart';
part 'host_class_declaration.dart';
part 'host_module_declaration.dart';
part 'host_conversion.dart';
part 'host_conversion_error.dart';
part 'host_declaration_validation.dart';
part 'host_default_validation.dart';
part 'host_parameters.dart';
part 'host_signature.dart';
part 'host_type_kind.dart';
part 'invalid_host_declaration.dart';

/// A value default or recipe marker, distinct from a required parameter.
final class HostDefault<T> {
  /// Records a default without executing code.
  const HostDefault.value(T value) : _value = (value: value, representation: T);

  /// Retains a default recipe without evaluating its creator.
  factory HostDefault.recipe({
    required String id,
    required int version,
    required T Function() create,
  }) {
    if (id.isEmpty) throw ArgumentError.value(id, 'id', 'Must be nonempty');
    if (version < 0) {
      throw ArgumentError.value(version, 'version', 'Must be nonnegative');
    }

    return _RecipeDefault(id, version, create);
  }

  const HostDefault._(T? value) : _value = (value: value, representation: T);

  /// The explicit default, including null or () for Python None.
  T get value => switch (_value.value) {
    final T stored when !isRecipe => stored,
    _ => throw StateError('Recipe default has no declaration value'),
  };

  final ({T? value, Type representation}) _value;

  /// Value defaults have no recipe identity.
  String? get id => null;

  /// Value defaults have no recipe version.
  int? get version => null;

  /// Whether this marker stores a recipe.
  bool get isRecipe => false;
}

final class _RecipeDefault<T> extends HostDefault<T> {
  const _RecipeDefault(this.id, this.version, this.create) : super._(null);
  @override
  final String id;
  @override
  final int version;
  final T Function() create;
  @override
  bool get isRecipe => true;
}

/// The five Python signature parameter kinds.
enum HostParameterKind {
  /// Positional arguments before the slash.
  positionalOnly,

  /// Arguments accepted by position or keyword.
  positionalOrKeyword,

  /// Arguments accepted only by keyword.
  keywordOnly,

  /// Variadic positional elements.
  varArgs,

  /// Variadic keyword elements.
  varKeywords,
}

/// A Python parameter and its descriptor, without a handler.
final class HostParameter<T> {
  /// A parameter before the positional-only separator.
  const HostParameter.positionalOnly(this.name, this.type, {this.defaultValue})
    : kind = HostParameterKind.positionalOnly,
      _validation = (representation: T, type: type);

  /// A parameter accepted by position or keyword.
  const HostParameter.positionalOrKeyword(
    this.name,
    this.type, {
    this.defaultValue,
  }) : kind = HostParameterKind.positionalOrKeyword,
       _validation = (representation: T, type: type);

  /// A parameter accepted only by keyword.
  const HostParameter.keywordOnly(this.name, this.type, {this.defaultValue})
    : kind = HostParameterKind.keywordOnly,
      _validation = (representation: T, type: type);

  /// A variadic positional element descriptor.
  const HostParameter.varArgs(this.name, this.type)
    : kind = HostParameterKind.varArgs,
      defaultValue = null,
      _validation = (representation: T, type: type);

  /// A variadic keyword element descriptor.
  const HostParameter.varKeywords(this.name, this.type)
    : kind = HostParameterKind.varKeywords,
      defaultValue = null,
      _validation = (representation: T, type: type);

  /// The Python spelling, independent of Dart identifiers.
  final String name;

  /// The parameter kind in Python signature order.
  final HostParameterKind kind;

  /// The value descriptor, or element descriptor for a variadic parameter.
  final HostType<T> type;

  /// Null means required unless the descriptor is omittable.
  final HostDefault<T>? defaultValue;

  final ({Type representation, HostType<T> type}) _validation;
}

/// Immutable, handler-free signature data for declaration consumers.
final class HostCallableShape {
  /// Copies parameter metadata into unmodifiable storage.
  HostCallableShape({
    required List<HostParameter<Object?>> parameters,
    required this.result,
    List<HostCallableShape> overloads = const [],
    this.isAsync = false,
  }) : parameters = List.unmodifiable(parameters),
       overloads = List.unmodifiable(overloads) {
    _validateParameters(this.parameters);
    _validateHintAnnotation(result);
    for (final parameter in this.parameters) {
      _validateHintAnnotation(parameter.type);
    }
  }

  /// Parameters in Python signature order.
  final List<HostParameter<Object?>> parameters;

  /// The bare result descriptor for both sync and async declarations.
  final HostType<Object?> result;

  /// Ordered checker alternatives, without executable implementations.
  final List<HostCallableShape> overloads;

  /// Whether Python sees an async declaration.
  final bool isAsync;
}
