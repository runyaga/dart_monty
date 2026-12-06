import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:dart_monty/src/core/host_answers.dart'
    show HostModules, ModuleRegistration;
import 'package:dart_monty/src/core/host_argument_binder.dart';
import 'package:dart_monty/src/protocol/declarations/host_default.dart';
import 'package:dart_monty/src/protocol/host_objects.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';

export 'package:dart_monty/src/protocol/declarations/host_default.dart'
    show DuplicateHostDeclaration;

part 'host_binding_classes.dart';
part 'host_binding_modules.dart';
part 'host_stub_symbols.dart';

/// The free callable declarations selected for checkout.
final class HostBindings {
  /// Copies and validates binder-produced functions.
  HostBindings({
    List<ExternalFunction> functions = const [],
    List<ExternalModule> modules = const [],
    List<ClassType<Object>> classes = const [],
    List<ClassInstance<Object>> receivers = const [],
    Map<String, ExternalModule Function()> moduleFactories = const {},
  }) : classes = List.unmodifiable(classes),
       receivers = List.unmodifiable(receivers),
       functions = List.unmodifiable(functions),
       modules = List.unmodifiable(modules),
       moduleFactories = Map.unmodifiable(moduleFactories) {
    final names = <String>{};
    for (final function in this.functions) {
      HostExecutable.of(function);
      if (!names.add(function.name)) {
        HostModuleDeclaration.duplicate(function.name);
      }
    }
    _validateClassNames(this.classes, this.receivers, names);
    _validateModuleNames(this.modules, names);
    _validateFactoryNames(this.moduleFactories.keys, names);
  }

  /// The declared class views exported into their nominal namespace.
  final List<ClassType<Object>> classes;

  /// The registered receivers and their class views.
  final List<ClassInstance<Object>> receivers;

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
    _prepareClassNames(bindings);
    _slots.addAll(namespace.symbols.keys);
    final callablePaths = _callablePaths(bindings, namespace);
    if (_slots.isNotEmpty || callablePaths.isNotEmpty) {
      stubModules.add('__main__');
    }
    _prepareReferences(callablePaths);
    namespace._checkHints(callablePaths);
    final conversion = _valueConversion();
    _checkReceivers(callablePaths.values, bindings);
    final shapePaths = _shapePaths(callablePaths, bindings);
    _memberShapes.addAll(shapePaths.keys);
    _initializeDefaults(shapePaths, conversion);
    _prepareFunctions(callablePaths, conversion);
    _modules.addAll(namespace.freeze(_functions, conversion));
  }

  final _views = <ClassType<Object>>{};
  final _classes = <String, ClassType<Object>>{};
  final _memberShapes = <HostCallableShape>{};
  final _defaultValues = Map<HostParameter<Object?>, Object?>.identity();
  late final HostValueConversion _conversion;
  late final Map<String, ({Object? value, bool supplied})> Function(
    List<Object?>,
    Map<String, Object?>,
  )
  Function(String, List<HostParameter<Object?>>)
  _createBinder = createHostArgumentBinderFactory(
    values: _defaultValues,
  );
  final _pipelines = <(String, HostCallableShape), _HostPipeline>{};

  final _references = Map<ExternalFunction, String>.identity();

  /// The checkout registry enters declared member dispatch.
  late final objects = HostObjects(invocationScope: _scope);

  /// Renders the global declaration projection sent with Configure.
  String stubs(String? manual) {
    if (_hasNoDeclarations) return manual ?? '';
    checkStubs(manual, uri: 'host:manual');
    return [
      ?manual,
      ..._classStubs(),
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
    return _DeclaredLookup({..._functions, ..._classes}, raw, _slots);
  }

  /// Rejects feed registrations before execution.
  void check(Map<String, MontyValue> entries) {
    if (_slots.isEmpty) return;
    for (final entry in entries.entries) {
      final value = entry.value;
      if (_slots.contains(entry.key)) {
        throw _FrozenHostDeclaration(entry.key);
      }
      _checkValue(value, {..._functions, ..._classes});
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
  final Map<String, MontyValue> declared;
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

void _checkValue(Object? root, Map<String, MontyValue> declared) =>
    visitHostValues(root, (value) {
      if (value is ExternalFunction && declared.containsKey(value.name)) {
        throw _FrozenHostDeclaration(value.name);
      }
    });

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
  Map<HostCallableShape, String> shapePaths,
  HostValueConversion conversion,
) {
  final recipes = Map<HostDefault<Object?>, Object?>.identity();
  final values = Map<HostParameter<Object?>, Object?>.identity();
  for (final entry in shapePaths.entries) {
    for (final parameter in entry.key.parameters) {
      final marker = parameter.defaultValue;
      if (marker == null) continue;
      values[parameter] = HostExecutable.defaultValue(
        parameter,
        conversion,
        entry.value,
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
  return _resolveNamespace(namespace, bindings);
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

typedef _HostPipeline =
    Object? Function(
      HostExecutable executable,
      List<MontyValue> args,
      Map<String, MontyValue> kwargs,
    );

extension on FrozenHostBindings {
  _HostPipeline _pipeline(String name, HostCallableShape shape) =>
      _pipelines.putIfAbsent((name, shape), () {
        final binder = _createBinder(name, shape.parameters);
        return (executable, args, kwargs) {
          final bound = binder(args, kwargs);
          final arguments = [
            for (final parameter in shape.parameters)
              _boundArgument(parameter, bound, _conversion),
          ];
          return executable.invoke(_Invocation('${++_invocations}'), arguments);
        };
      });
}

extension on FrozenHostBindings {
  void _prepareFunctions(
    Map<String, ExternalFunction> callablePaths,
    HostValueConversion conversion,
  ) {
    for (final entry in callablePaths.entries) {
      final function = entry.value;
      final executable = HostExecutable.of(function);
      _shapes[entry.key] = executable.shape;
      final invoke = _pipeline(function.name, executable.shape);
      _functions[entry.key] = ExternalFunction(entry.key, (args, kwargs) {
        final result = invoke(executable, args, kwargs);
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
      if (_isDirectChild(key, prefix) &&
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

extension on FrozenHostBindings {
  String _callableReference(Object reference) {
    if (reference is BoundMethod) {
      _checkBoundReceiver(reference);
      return reference.name;
    }
    final function = reference as ExternalFunction;
    final path = _references[function];
    HostInvocation.checkRegistered(function, path != null);
    if (path != null) return path;
    final adapter = _functions[function.name];
    if (_slots.contains(function.name) && !identical(adapter, function)) {
      throw _FrozenHostDeclaration(function.name);
    }
    return function.name;
  }

  bool get _hasNoDeclarations => _slots.isEmpty && _views.isEmpty;

  Iterable<String> _classStubs() sync* {
    yield _stubImports;
    if (_views.isNotEmpty) yield 'from typing import Never';
    for (final wrapper in _views) {
      yield _classStub(
        wrapper,
        name: _classes.containsValue(wrapper)
            ? wrapper.value.name
            : '_${wrapper.value.name}View_${wrapper.id.replaceAll('-', '')}',
      );
    }
  }

  void _prepareClassNames(HostBindings? bindings) {
    for (final wrapper in bindings?.classes ?? <ClassType<Object>>[]) {
      final path = _classPath(wrapper);
      if (!path.contains('.')) _classes[path] = wrapper;
    }
  }

  void _prepareReferences(
    Map<String, ExternalFunction> callablePaths,
  ) {
    for (final entry in callablePaths.entries) {
      _references.putIfAbsent(entry.value, () => entry.key);
    }
  }

  Map<HostCallableShape, String> _shapePaths(
    Map<String, ExternalFunction> callablePaths,
    HostBindings? bindings,
  ) {
    _views.addAll({
      ...?bindings?.classes,
      for (final receiver in bindings?.receivers ?? <ClassInstance<Object>>[])
        receiver.classType,
    });
    return {
      for (final entry in callablePaths.entries)
        HostExecutable.of(entry.value).shape: entry.key,
      for (final wrapper in _views)
        for (final shape in wrapper.declarationShapes)
          shape: _classPath(wrapper),
    };
  }
}

extension on FrozenHostBindings {
  void _checkBoundReceiver(BoundMethod reference) {
    if (isDeclaredHostWrapper(reference.receiver) &&
        !identical(objects[reference.receiverId], reference.receiver)) {
      HostInvocation.unregistered(reference.name);
    }
  }
}

void _validateClassNames(
  List<ClassType<Object>> classes,
  List<ClassInstance<Object>> receivers,
  Set<String> names,
) {
  _validateClasses(classes, receivers);
  for (final wrapper in classes) {
    final path = _classPath(wrapper);
    if (!names.add(path)) HostModuleDeclaration.duplicate(path);
  }
}

String _classPath(ClassType<Object> wrapper) =>
    wrapper.value.type?.qualifiedName ??
    (throw StateError('Missing class path'));

_ModuleNamespace _resolveNamespace(
  _ModuleNamespace namespace,
  HostBindings? bindings,
) {
  for (final wrapper in bindings?.classes ?? <ClassType<Object>>[]) {
    namespace._put(_classPath(wrapper), wrapper);
  }
  namespace.resolveCallables();
  return namespace;
}

extension on FrozenHostBindings {
  Object? _scope(MontyValue? wrapper, Object? Function() body) {
    final view = switch (wrapper) {
      ClassInstance(:final classType) => classType,
      final ClassType<Object> type => type,
      _ => null,
    };
    if (view != null && view.value.type != null && !_views.contains(view)) {
      HostInvocation.unregistered(view.value.name);
    }
    return HostInvocation.scope(
      body,
      _dispatchMember,
      acceptsCallable: _conversion.acceptsCallable,
      validateCallable: _conversion.validateCallable,
    );
  }
}

void _checkReceivers(
  Iterable<ExternalFunction> functions,
  HostBindings? bindings,
) {
  for (final function in functions) {
    final receiver = HostExecutable.of(function).receiver;
    if (receiver != null &&
        !(bindings?.receivers.contains(receiver) ?? false)) {
      HostInvocation.unregistered(function.name);
    }
  }
}

extension on FrozenHostBindings {
  HostValueConversion _valueConversion() {
    final conversion = HostValueConversion.checked(
      HostValueConversion(
        acceptsCallable: _acceptsCallable,
      ),
      allowCoercion: true,
      readRawWrappers: false,
      validateCallable: _callableReference,
    );
    readHostWrappersWith(conversion, _wrapperChildren);

    return conversion;
  }
}

void _validateModuleNames(List<ExternalModule> modules, Set<String> names) {
  final namespace = _ModuleNamespace(modules);
  for (final name in namespace.symbols.keys) {
    if (!names.add(name)) HostModuleDeclaration.duplicate(name);
  }
}

void _validateFactoryNames(Iterable<String> paths, Set<String> names) {
  for (final path in paths) {
    HostModuleDeclaration.checkPath(path);
    if (!names.add(path)) HostModuleDeclaration.duplicate(path);
  }
}

extension on FrozenHostBindings {
  void _initializeDefaults(
    Map<HostCallableShape, String> shapePaths,
    HostValueConversion conversion,
  ) {
    final values = _prepareDefaults(shapePaths, conversion);
    _conversion = conversion;
    _defaultValues.addAll(values);
  }
}

extension on FrozenHostBindings {
  bool _acceptsCallable(ExternalFunction reference, HostCallableShape shape) {
    try {
      _callableReference(reference);
      return identical(HostInvocation.shapeOf(reference), shape);
    } on FrozenHostDeclaration {
      return false;
    } on UndeclaredHostCallable {
      return false;
    }
  }

  Iterable<Object?> _wrapperChildren(Object value) => switch (_scope(
    value as MontyValue,
    () => hostWrapperChildren(value),
  )) {
    final Iterable<Object?> children => children,
    _ => throw StateError('Wrapper children were not read'),
  };
}
