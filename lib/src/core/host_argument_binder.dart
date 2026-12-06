import 'package:collection/collection.dart';
import 'package:dart_monty/src/protocol/declarations/host_default.dart';
import 'package:dart_monty/src/protocol/declarations/host_optional.dart';
import 'package:dart_monty/src/protocol/monty_snapshot.dart';
import 'package:dart_monty/src/protocol/python_exception.g.dart';

/// Creates binders sharing recipe defaults within one checkout.
Map<String, ({Object? value, bool supplied})> Function(
  List<Object?> positional,
  Map<String, Object?> keywords,
)
Function(String name, List<HostParameter<Object?>> parameters)
createHostArgumentBinderFactory({
  required Map<HostParameter<Object?>, Object?> values,
}) {
  final defaults = _HostArgumentDefaultStore(values);

  return (name, parameters) =>
      _HostArgumentBinder(name, parameters, defaults: defaults)._bind;
}

/// Internal argument binding over validated, ordered H1 parameters.
final class _HostArgumentBinder {
  /// Retains the callable name and checkout default store.
  _HostArgumentBinder(
    this._name,
    List<HostParameter<Object?>> parameters, {
    required _HostArgumentDefaultStore defaults,
  }) : _parameters = List.unmodifiable(parameters),
       _defaults = defaults;

  /// Python's qualified callable name.
  final String _name;

  /// Parameters in validated signature order.
  final List<HostParameter<Object?>> _parameters;

  /// Default values owned by one checkout.
  final _HostArgumentDefaultStore _defaults;

  /// Returns values with their supplied status, before handler entry.
  Map<String, ({Object? value, bool supplied})> _bind(
    List<Object?> positional,
    Map<String, Object?> keywords,
  ) {
    final binding = _Binding(_name, _parameters, positional, keywords)
      ..assignPositional()
      ..assignKeywords()
      ..checkOverflow()
      ..checkMissing();

    return Map.unmodifiable({
      for (final parameter in _parameters)
        parameter.name: _resolved(parameter, binding.values, _defaults),
    });
  }
}

/// Internal recipe storage shared by binders in one checkout.
final class _HostArgumentDefaultStore {
  /// Copies defaults evaluated before declaration exposure.
  _HostArgumentDefaultStore(Map<HostParameter<Object?>, Object?> values)
    : _values = Map.identity()..addAll(values);

  final Map<HostParameter<Object?>, Object?> _values;

  /// Returns a prepared value, including null.
  Object? _resolve(HostParameter<Object?> marker) {
    if (!_values.containsKey(marker)) {
      throw StateError('Default missing from checkout store');
    }
    return _values[marker];
  }
}

bool _isPositional(HostParameter<Object?> parameter) =>
    parameter.kind == HostParameterKind.positionalOnly ||
    parameter.kind == HostParameterKind.positionalOrKeyword;

Never _fail(String name, String message) =>
    throw ExternalException(PythonException.typeError, '$name() $message');

String _names(List<String> names) {
  final quoted = names.map((name) => "'$name'").toList();
  return switch (quoted) {
    [final only] => only,
    [final first, final second] => '$first and $second',
    [...final rest, final last] => "${rest.join(', ')}, and $last",
    _ => '',
  };
}

({Object? value, bool supplied}) _resolved(
  HostParameter<Object?> parameter,
  Map<String, Object?> values,
  _HostArgumentDefaultStore defaults,
) {
  final supplied = values.containsKey(parameter.name);
  if (supplied) {
    final value = values[parameter.name];

    return (
      value: parameter.type.kind == HostTypeKind.omittable
          ? HostOptional.present(value)
          : value,
      supplied: true,
    );
  }
  final fallback = parameter.defaultValue;
  if (fallback == null) {
    return (value: const HostOptional<Object?>.absent(), supplied: false);
  }

  return (
    value: defaults._resolve(parameter),
    supplied: false,
  );
}

final class _Binding {
  _Binding(this.name, this.parameters, this.positional, this.keywords);

  final String name;
  final List<HostParameter<Object?>> parameters;
  final List<Object?> positional;
  final Map<String, Object?> keywords;
  final values = <String, Object?>{};

  List<HostParameter<Object?>> get positionalParameters =>
      parameters.where(_isPositional).toList();

  void assignPositional() {
    final slots = positionalParameters;
    for (var i = 0; i < slots.length && i < positional.length; i++) {
      if (slots.elementAtOrNull(i) case final parameter?) {
        values[parameter.name] = positional.elementAtOrNull(i);
      }
    }
    for (final parameter in parameters) {
      if (parameter.kind == HostParameterKind.varArgs) {
        values[parameter.name] = positional.skip(slots.length).toList();
      }
      if (parameter.kind == HostParameterKind.varKeywords) {
        values[parameter.name] = <String, Object?>{};
      }
    }
  }

  void assignKeywords() {
    final named = {
      for (final parameter in parameters)
        if (parameter.kind == HostParameterKind.positionalOrKeyword ||
            parameter.kind == HostParameterKind.keywordOnly)
          parameter.name: parameter,
    };
    for (final entry in keywords.entries) {
      if (named.containsKey(entry.key)) {
        if (values.containsKey(entry.key)) {
          _fail(name, "got multiple values for argument '${entry.key}'");
        }
        values[entry.key] = entry.value;
      } else {
        _extraKeyword(entry.key, entry.value);
      }
    }
  }

  void checkOverflow() {
    final slots = positionalParameters;
    if (positional.length <= slots.length ||
        parameters.any((p) => p.kind == HostParameterKind.varArgs)) {
      return;
    }
    final required = slots.where(_required).length;
    final range = required == slots.length
        ? '${slots.length}'
        : 'from $required to ${slots.length}';
    final noun = slots.length == 1 && required == 1 ? 'argument' : 'arguments';
    final kwCount = parameters
        .where((p) => p.kind == HostParameterKind.keywordOnly)
        .where((p) => values.containsKey(p.name))
        .length;
    final given = _given(positional.length, kwCount);
    _fail(name, 'takes $range positional $noun but $given given');
  }

  void checkMissing() {
    _missing(positionalParameters, 'positional');
    _missing(
      parameters.where((p) => p.kind == HostParameterKind.keywordOnly),
      'keyword-only',
    );
  }

  void _extraKeyword(String key, Object? value) {
    final collector = parameters
        .where((p) => p.kind == HostParameterKind.varKeywords)
        .singleOrNull;
    if (values[collector?.name] case final Map<String, Object?> collected) {
      collected[key] = value;

      return;
    }
    final positionalOnly = parameters
        .where((p) => p.kind == HostParameterKind.positionalOnly)
        .where((p) => keywords.containsKey(p.name))
        .map((p) => p.name)
        .toList();
    if (positionalOnly.isNotEmpty) {
      _fail(
        name,
        'got some positional-only arguments passed as '
        "keyword arguments: '${positionalOnly.join(', ')}'",
      );
    }
    _fail(name, "got an unexpected keyword argument '$key'");
  }

  void _missing(Iterable<HostParameter<Object?>> slots, String kind) {
    final missing = slots
        .where(_required)
        .where((p) => !values.containsKey(p.name))
        .map((p) => p.name)
        .toList();
    if (missing.isEmpty) return;
    final noun = missing.length == 1 ? 'argument' : 'arguments';
    _fail(
      name,
      'missing ${missing.length} required $kind $noun: '
      '${_names(missing)}',
    );
  }
}

bool _required(HostParameter<Object?> parameter) =>
    parameter.defaultValue == null &&
    parameter.type.kind != HostTypeKind.omittable;

String _given(int positional, int keywords) {
  if (keywords == 0) return '$positional ${positional == 1 ? 'was' : 'were'}';
  final noun = keywords == 1 ? 'argument' : 'arguments';

  final positionalNoun = positional == 1 ? 'argument' : 'arguments';

  return '$positional positional $positionalNoun (and $keywords keyword-only '
      '$noun) were';
}
