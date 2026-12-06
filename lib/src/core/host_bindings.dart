import 'dart:collection';

import 'package:collection/collection.dart';

import 'package:dart_monty/src/core/host_answers.dart'
    show HostModules, ModuleRegistration;
import 'package:dart_monty/src/core/host_argument_binder.dart';
import 'package:dart_monty/src/protocol/declarations/host_default.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';

export 'package:dart_monty/src/protocol/declarations/host_default.dart'
    show DuplicateHostDeclaration;

part 'host_binding_modules.dart';
part 'host_stub_symbols.dart';

/// The free callable declarations selected for checkout.
final class HostBindings {
  /// Copies and validates binder-produced functions.
  HostBindings({
    List<ExternalFunction> functions = const [],
    List<ExternalModule> modules = const [],
    Map<String, ExternalModule Function()> moduleFactories = const {},
  }) : functions = List.unmodifiable(functions),
       modules = List.unmodifiable(modules),
       moduleFactories = Map.unmodifiable(moduleFactories) {
    final names = <String>{};
    for (final function in this.functions) {
      HostExecutable.of(function);
      if (!names.add(function.name)) {
        HostModuleDeclaration.duplicate(function.name);
      }
    }
    final namespace = _ModuleNamespace(this.modules);
    for (final name in namespace.symbols.keys) {
      if (!names.add(name)) HostModuleDeclaration.duplicate(name);
    }
    for (final path in this.moduleFactories.keys) {
      HostModuleDeclaration.checkPath(path);
      if (!names.add(path)) HostModuleDeclaration.duplicate(path);
    }
  }

  /// The declared modules selected for each checkout.
  final List<ExternalModule> modules;

  /// Synchronous factories evaluated once per checkout.
  final Map<String, ExternalModule Function()> moduleFactories;

  /// Immutable membership shared as declaration data across checkouts.
  final List<ExternalFunction> functions;
}

/// A feed attempts to replace a declared symbol.
final class FrozenHostDeclaration implements Exception {
  /// Identifies the frozen symbol.
  const FrozenHostDeclaration._(this.path);

  /// The frozen symbol.
  final String path;

  /// The affected parameter, when applicable.
  String? get parameterPath => null;

  /// The boundary violation.
  String get reason => 'A raw registration collides with a frozen declaration';

  /// Conflicting identities, when applicable.
  List<String> get identities => const [];

  /// Conflicting sources, when applicable.
  List<String> get sourceLocations => const [];

  /// The expected compatibility fingerprint, when applicable.
  String? get expected => null;

  /// The actual compatibility fingerprint, when applicable.
  String? get actual => null;
}

/// Internal checkout-owned defaults and dispatch adapters.
final class FrozenHostBindings {
  /// Prepares every default before exposing any callable.
  FrozenHostBindings(HostBindings? bindings) {
    final namespace = _checkoutNamespace(bindings);
    stubModules.addAll(namespace.modules.keys);
    _slots.addAll(namespace.symbols.keys);
    final callablePaths = _callablePaths(bindings, namespace);
    if (_slots.isNotEmpty || callablePaths.isNotEmpty) {
      stubModules.add('__main__');
    }
    final selected = callablePaths.values;
    namespace._checkHints(callablePaths);
    final conversion = HostValueConversion(
      acceptsCallable: (reference, shape) => selected.any(
        (function) =>
            identical(function, reference) &&
            identical(HostExecutable.of(function).shape, shape),
      ),
    );
    final values = _prepareDefaults(callablePaths, conversion);
    _prepareFunctions(callablePaths, conversion, values);
    _modules.addAll(namespace.freeze(_functions, conversion));
  }

  /// Renders the global declaration projection sent with Configure.
  String stubs(String? manual) {
    if (_slots.isEmpty) return manual ?? '';
    checkStubs(manual, uri: 'host:manual');
    return [
      ?manual,
      _stubImports,
      for (final entry in _functions.entries.where(
        (candidate) => !candidate.key.contains('.'),
      ))
        _functionStub(
          entry.key,
          _shapes[entry.key] ?? (throw StateError('Missing callable shape')),
        ),
    ].join('\n');
  }

  /// Rejects manual declarations that claim frozen namespace slots.
  void checkStubs(String? source, {required String uri, String module = ''}) {
    if (source == null || _slots.isEmpty) return;
    for (final symbol in _stubSymbols(source, module)) {
      if (_slots.contains(symbol.path)) {
        throw _HostStubCollision(symbol.path, [
          '$uri:${symbol.line}:${symbol.column}',
          'host:declared/${symbol.path}:1:1',
        ]);
      }
    }
  }

  /// Module paths with generated stub projections.
  final stubModules = <String>{};

  final _shapes = <String, HostCallableShape>{};

  static final _declarations = Expando<HostCallableShape>();

  /// Finds the callable shape shared by dispatch, stubs and hints.
  static HostCallableShape? declarationOf(Object? value) =>
      value is ExternalFunction ? _declarations[value] : null;

  final _modules = <String, ExternalModule>{};

  /// Adds checkout-owned modules while preserving unrelated raw entries.
  Future<Map<String, Object?>> modules(Map<String, Object?> raw) async {
    if (_slots.isEmpty) return raw;
    void check(String path, Object? value, {bool live = false}) {
      Never collision(String name) => live
          ? throw _FrozenHostDeclaration(name)
          : HostModuleDeclaration.duplicate(name);
      HostModules.visitStubs({path: value}, (module, source) {
        checkStubs(source, uri: 'host:manual/$module.pyi', module: module);
      });
      if (_slots.contains(path)) collision(path);
      HostModules.visitCallables({path: value}, (name, function) {
        if (_slots.contains(name)) collision(name);
        if (_functions.containsKey(function.name)) collision(function.name);
      });
    }

    final lookup = _ModuleLookup(_modules, raw, check);
    for (final entry in raw.entries.toList()) {
      check(entry.key, entry.value);
      final registration = entry.value;
      if (registration is ModuleRegistration) {
        final prepared = await HostModules.prepareRegistration(
          registration,
          (module) => check(entry.key, ModuleRegistration.module(module)),
        );
        lookup.prepared[entry.key] = (registration, prepared);
      }
    }
    return lookup;
  }

  final _slots = <String>{};

  final _functions = <String, ExternalFunction>{};
  int _invocations = 0;

  /// Keeps unrelated raw entries live and protects frozen slots.
  Map<String, MontyValue> lookup(Map<String, MontyValue> raw) {
    if (_slots.isEmpty) return raw;
    check(raw);
    return _DeclaredLookup(_functions, raw, _slots);
  }

  /// Rejects feed registrations before execution.
  void check(Map<String, MontyValue> entries) {
    if (_slots.isEmpty) return;
    for (final entry in entries.entries) {
      final value = entry.value;
      if (_slots.contains(entry.key)) {
        throw _FrozenHostDeclaration(entry.key);
      }
      _checkValue(value, _functions);
    }
  }
}

final class _Invocation implements HostCall {
  const _Invocation(this.invocationId);
  @override
  final String invocationId;
}

final class _DeclaredLookup extends MapBase<String, MontyValue> {
  _DeclaredLookup(this.declared, this.raw, this.slots);
  final Set<String> slots;
  final Map<String, ExternalFunction> declared;
  final Map<String, MontyValue> raw;

  @override
  MontyValue? operator [](Object? key) {
    final value = raw[key];
    if (key is String && slots.contains(key) && value != null) {
      throw _FrozenHostDeclaration(key);
    }
    _checkValue(value, declared);
    return declared[key] ?? value;
  }

  @override
  Iterable<String> get keys => {...declared.keys, ...raw.keys};
  @override
  void operator []=(String key, MontyValue value) =>
      throw _FrozenHostDeclaration(key);
  @override
  void clear() => throw const _FrozenHostDeclaration('');
  @override
  MontyValue? remove(Object? key) => throw _FrozenHostDeclaration('$key');
}

void _checkValue(Object? root, Map<String, ExternalFunction> declared) {
  final pending = <Object?>[root];
  final visited = HashSet<Object>.identity();
  while (pending.isNotEmpty) {
    final value = pending.removeLast();
    if (value == null || !visited.add(value)) continue;
    if (value is ExternalFunction && declared.containsKey(value.name)) {
      throw _FrozenHostDeclaration(value.name);
    }
    _pendingValues(value, pending);
  }
}

/// Manual stub text claims a declared symbol.
final class HostStubCollision implements Exception {
  HostStubCollision._(this.path, List<String> sources)
    : sourceLocations = List.unmodifiable(sources);

  /// The colliding qualified symbol.
  final String path;

  /// The affected parameter, when applicable.
  String? get parameterPath => null;

  /// The boundary violation.
  String get reason => 'Manual stub text claims a declared symbol';

  /// Conflicting identities, when applicable.
  List<String> get identities => const [];

  /// The manual and declared sources, in order.
  final List<String> sourceLocations;

  /// The expected compatibility fingerprint, when applicable.
  String? get expected => null;

  /// The actual compatibility fingerprint, when applicable.
  String? get actual => null;
}

Map<String, ExternalFunction> _callablePaths(
  HostBindings? bindings,
  _ModuleNamespace namespace,
) {
  final functions = bindings?.functions ?? <ExternalFunction>[];
  final paths = <String, ExternalFunction>{
    for (final function in functions) function.name: function,
    ...namespace.callables,
  };
  if (paths.length != functions.length + namespace.callables.length) {
    HostModuleDeclaration.duplicate('');
  }
  return paths;
}

Map<HostParameter<Object?>, Object?> _prepareDefaults(
  Map<String, ExternalFunction> callablePaths,
  HostValueConversion conversion,
) {
  final recipes = Map<HostDefault<Object?>, Object?>.identity();
  final values = Map<HostParameter<Object?>, Object?>.identity();
  for (final entry in callablePaths.entries) {
    for (final parameter in HostExecutable.of(entry.value).shape.parameters) {
      final marker = parameter.defaultValue;
      if (marker == null) continue;
      values[parameter] = HostExecutable.defaultValue(
        parameter,
        conversion,
        entry.key,
        recipes,
      );
    }
  }
  return values;
}

Object? _boundArgument(
  HostParameter<Object?> parameter,
  Map<String, ({Object? value, bool supplied})> bound,
  HostValueConversion conversion,
) {
  final argument = bound[parameter.name];
  if (argument == null) throw StateError('Missing bound argument');
  return argument.supplied
      ? HostExecutable.argument(parameter, argument.value, conversion)
      : HostExecutable.omitted(parameter, argument.value);
}

void _pendingValues(Object value, List<Object?> pending) {
  switch (value) {
    case MontyDict(:final pairs):
      for (final (key, item) in pairs) {
        pending
          ..add(key)
          ..add(item);
      }
    case ExternalModule(attrs: final Map<String, Object?> attributes) ||
        MontyClassProxy(attrs: final Map<String, Object?> attributes) ||
        MontyClassTypeProxy(attrs: final Map<String, Object?> attributes):
      pending.addAll(attributes.values);
    case final Map<Object?, Object?> items:
      pending
        ..addAll(items.keys)
        ..addAll(items.values);
    default:
      pending.addAll(_sequenceValues(value));
  }
}

_ModuleNamespace _checkoutNamespace(HostBindings? bindings) {
  final namespace = _ModuleNamespace([
    ...?bindings?.modules,
    for (final entry
        in bindings?.moduleFactories.entries ??
            <MapEntry<String, ExternalModule Function()>>[])
      _factoryModule(entry),
  ]);
  for (final function in bindings?.functions ?? <ExternalFunction>[]) {
    if (namespace.symbols.containsKey(function.name)) {
      HostModuleDeclaration.duplicate(function.name);
    }
    namespace.symbols[function.name] = function;
  }
  namespace.resolveCallables();
  return namespace;
}

Iterable<Object?> _sequenceValues(Object value) {
  switch (value) {
    case MontyList(items: final Iterable<Object?> children) ||
        MontyTuple(items: final Iterable<Object?> children) ||
        MontyNamedTuple(items: final Iterable<Object?> children) ||
        MontySet(items: final Iterable<Object?> children) ||
        MontyFrozenSet(items: final Iterable<Object?> children) ||
        (List<Object?>() && final Iterable<Object?> children) ||
        (Set<Object?>() && final Iterable<Object?> children):
      return children;
    default:
      return const [];
  }
}

final class _FrozenHostDeclaration extends FrozenHostDeclaration {
  const _FrozenHostDeclaration(super.path) : super._();

  @override
  String toString() => 'FrozenHostDeclaration: $path: $reason';
}

final class _HostStubCollision extends HostStubCollision {
  _HostStubCollision(super.path, super.sources) : super._();

  @override
  String toString() => 'HostStubCollision: $path: $reason';
}

extension on FrozenHostBindings {
  void _prepareFunctions(
    Map<String, ExternalFunction> callablePaths,
    HostValueConversion conversion,
    Map<HostParameter<Object?>, Object?> values,
  ) {
    final createBinder = createHostArgumentBinderFactory(values: values);
    for (final entry in callablePaths.entries) {
      final function = entry.value;
      final executable = HostExecutable.of(function);
      _shapes[entry.key] = executable.shape;
      final binder = createBinder(function.name, executable.shape.parameters);
      _functions[entry.key] = ExternalFunction(entry.key, (args, kwargs) {
        final bound = binder(args, kwargs);
        final arguments = [
          for (final parameter in executable.shape.parameters)
            _boundArgument(parameter, bound, conversion),
        ];
        final result = executable.invoke(
          _Invocation('${++_invocations}'),
          arguments,
        );
        return conversion.encode(
          executable.shape.result,
          result,
          path: entry.key,
        );
      }, docstring: function.docstring);
      FrozenHostBindings._declarations[_functions[entry.key] ??
              (throw StateError('Missing callable adapter'))] =
          executable.shape;
    }
  }
}

extension on _ModuleNamespace {
  Set<String> _hintNames(String prefix) => {
    for (final MapEntry(:key, :value) in symbols.entries)
      if (key.startsWith(prefix) &&
          !key.substring(prefix.length).contains('.') &&
          value is! HostAttribute &&
          (prefix.isNotEmpty || value is! ExternalModule))
        key.substring(prefix.length),
  };

  void _checkHints(Map<String, ExternalFunction> callablePaths) {
    for (final entry in callablePaths.entries) {
      final prefix = _hintPrefix(entry.key);
      HostExecutable.of(entry.value, hintNames: _hintNames(prefix));
    }
    for (final entry in symbols.entries) {
      if (entry.value case final HostAttribute attribute) {
        final prefix = entry.key.substring(0, entry.key.lastIndexOf('.') + 1);
        HostModuleDeclaration.checkHints(attribute.type, _hintNames(prefix));
      }
    }
  }

  String _hintPrefix(String path) {
    if (symbols[path] case final String target) return _hintPrefix(target);
    return path.substring(0, path.lastIndexOf('.') + 1);
  }
}
