part of 'host_bindings.dart';

ExternalModule _factoryModule(
  MapEntry<String, ExternalModule Function()> entry,
) {
  final module = entry.value();
  if (module.name != entry.key) {
    HostModuleDeclaration.invalid(
      entry.key,
      'Factory returned a different path',
    );
  }
  return module;
}

final class _ModuleNamespace {
  _ModuleNamespace(List<ExternalModule> roots) {
    roots.forEach(_register);
  }

  void resolveCallables() {
    Object? target(String path, Set<String> active) {
      if (!active.add(path)) {
        HostModuleDeclaration.invalid(path, 'Re-export cycle');
      }
      final symbol = symbols[path];
      return symbol is String ? target(symbol, active) : symbol;
    }

    for (final entry in symbols.entries) {
      if (entry.value is String) {
        final value = target(entry.key, {});
        if (value is ExternalFunction) callables[entry.key] = value;
      }
    }
  }

  final modules = <String, ExternalModule>{};
  final symbols = <String, Object>{};
  final callables = <String, ExternalFunction>{};

  void _put(String path, Object value) {
    if (symbols.containsKey(path)) HostModuleDeclaration.duplicate(path);
    symbols[path] = value;
  }

  void _register(ExternalModule module) {
    final path = module.name;
    if (path == null) {
      HostModuleDeclaration.invalid('', 'Expected declared module');
    }
    _put(path, module);
    modules[path] = module;
    for (final function in module.functions) {
      final name = '$path.${function.name}';
      _put(name, function);
      callables[name] = function;
    }
    for (final attribute in module.attributes) {
      _put('$path.${attribute.name}', attribute);
    }
    for (final entry in module.reexports.entries) {
      _put('$path.${entry.key}', entry.value);
    }
    module.modules.forEach(_register);
  }

  Map<String, ExternalModule> freeze(
    Map<String, ExternalFunction> functions,
    HostValueConversion conversion,
  ) {
    final resolver = _ModuleResolver(symbols, functions, conversion);
    for (final path in symbols.keys) {
      final dot = path.lastIndexOf('.');
      if (dot >= 0 && !modules.containsKey(path.substring(0, dot))) {
        HostModuleDeclaration.invalid(path, 'Missing parent module');
      }
    }
    return {
      for (final path in modules.keys.where(
        (modulePath) => !modulePath.contains('.'),
      ))
        path:
            (resolver.resolve(path) ?? (throw StateError('Missing module')))
                as ExternalModule,
    };
  }
}

String _aliasStub(String local, String target) {
  final parts = target.split('.');
  final name = parts.removeLast();
  final owner = parts.isEmpty ? '__main__' : parts.join('.');
  return 'from $owner import $name as $local';
}

const _stubImports =
    'from typing import Any, Callable, Literal, Optional, Union, overload';

String _functionStub(String name, HostCallableShape shape) =>
    _CallableStub(name, shape).render();

final class _CallableStub {
  const _CallableStub(
    this.name,
    this.shape, {
    this.receiver,
    this.resultAnnotation,
  });
  final String name;
  final HostCallableShape shape;
  final String? receiver;
  final String? resultAnnotation;

  String render() => [
    for (final alternative in shape.overloads) ...[
      '@overload',
      _signature(alternative),
    ],
    _signature(shape),
  ].join('\n');

  String _signature(HostCallableShape signature) {
    final stub = _signatureStub(name, signature, isAsync: shape.isAsync);
    final withReceiver = receiver == null
        ? stub
        : stub.replaceFirst(
            '(',
            '($receiver${signature.parameters.isEmpty ? '' : ', '}',
          );
    return resultAnnotation == null
        ? withReceiver
        : withReceiver.replaceFirst(
            '-> ${signature.result.annotation}:',
            '-> $resultAnnotation:',
          );
  }
}

String _signatureStub(
  String name,
  HostCallableShape shape, {
  required bool isAsync,
}) {
  final parameters = <String>[];
  var keywordMarker = false;
  for (var i = 0; i < shape.parameters.length; i++) {
    final parameter = shape.parameters[i];
    final kind = parameter.kind;
    if (kind == HostParameterKind.keywordOnly && !keywordMarker) {
      parameters.add('*');
      keywordMarker = true;
    }
    if (kind == HostParameterKind.varArgs) keywordMarker = true;
    parameters.add(_parameterStub(parameter));
    if (kind == HostParameterKind.positionalOnly &&
        (i + 1 == shape.parameters.length ||
            shape.parameters.elementAtOrNull(i + 1)?.kind !=
                HostParameterKind.positionalOnly)) {
      parameters.add('/');
    }
  }
  final asyncPrefix = isAsync ? 'async ' : '';
  return '${asyncPrefix}def $name(${parameters.join(', ')}) -> '
      '${shape.result.annotation}: ...';
}

final class _ModuleLookup extends MapBase<String, Object?> {
  _ModuleLookup(this.declared, this.raw, this.check);

  final void Function(String, Object?, {bool live}) check;
  final prepared = <String, (ModuleRegistration, ModuleRegistration)>{};
  final Map<String, ExternalModule> declared;
  final Map<String, Object?> raw;

  @override
  Object? operator [](Object? key) {
    final declaration = declared[key];
    if (declaration != null) {
      if (raw.containsKey(key)) throw _FrozenHostDeclaration('$key');
      return ModuleRegistration.module(declaration);
    }
    final value = raw[key];
    if (key is! String) return value;
    check(key, value, live: true);
    if (value is! ModuleRegistration) return value;
    final cached = prepared[key];
    if (cached != null && identical(cached.$1, value)) return cached.$2;
    final guarded = HostModules.guardRegistration(
      value,
      (module) => check(key, ModuleRegistration.module(module), live: true),
    );
    prepared[key] = (value, guarded);
    return guarded;
  }

  @override
  Iterable<String> get keys => {...declared.keys, ...raw.keys};
  @override
  void operator []=(String key, Object? value) {
    check(key, value, live: true);
    raw[key] = value;
    prepared.remove(key);
  }

  @override
  void clear() => throw const _FrozenHostDeclaration('');
  @override
  Object? remove(Object? key) {
    if (declared.containsKey(key)) throw _FrozenHostDeclaration('$key');
    return raw.remove(key);
  }
}

final class _ModuleResolver {
  _ModuleResolver(this.symbols, this.functions, this.conversion);

  final Map<String, Object> symbols;
  final Map<String, ExternalFunction> functions;
  final HostValueConversion conversion;
  final resolved = <String, Object?>{};
  final active = <String>{};

  Object? resolve(String path) {
    if (resolved.containsKey(path)) return resolved[path];
    if (!active.add(path)) {
      HostModuleDeclaration.invalid(path, 'Re-export cycle');
    }
    final symbol = symbols[path];
    final Object? value;
    switch (symbol) {
      case final String target:
        value = functions[path] ?? resolve(target);
      case final ExternalFunction _:
        value = functions[path];
      case final ClassType<Object> wrapper:
        value = wrapper;
      case final HostAttribute attribute:
        value = conversion.encode(
          attribute.type,
          attribute.dartValue,
          path: path,
        );
      case final ExternalModule module:
        value = _module(path, module);
      default:
        HostModuleDeclaration.invalid(path, 'Missing re-export target');
    }
    active.remove(path);
    resolved[path] = value;
    return value;
  }

  ExternalModule _module(String path, ExternalModule module) {
    final attrs = <String, Object?>{'__doc__': ?module.docstring};
    final prefix = '$path.';
    for (final name in symbols.keys.where(
      (symbolName) => _isDirectChild(symbolName, prefix),
    )) {
      attrs[name.substring(prefix.length)] = resolve(name);
    }
    final all = module.all;
    if (all != null) {
      for (final name in all) {
        if (!attrs.containsKey(name)) {
          HostModuleDeclaration.invalid('$path.$name', 'Unresolved export');
        }
      }
      attrs['__all__'] = all;
    }
    return freezeDeclaredModule(module, attrs, _moduleStubs(module, symbols));
  }
}

String _localModuleName(ExternalModule module) {
  final name = module.name;
  if (name == null) throw StateError('Expected declared module');
  return name.substring(name.lastIndexOf('.') + 1);
}

String _parameterStub(HostParameter<Object?> parameter) {
  final kind = parameter.kind;
  final prefix = switch (kind) {
    HostParameterKind.varArgs => '*',
    HostParameterKind.varKeywords => '**',
    _ => '',
  };
  final fallback =
      parameter.defaultValue != null ||
          parameter.type.kind == HostTypeKind.omittable
      ? ' = ...'
      : '';
  return '$prefix${parameter.name}: ${parameter.type.annotation}$fallback';
}

String _moduleStubs(ExternalModule module, Map<String, Object> symbols) => [
  ..._moduleClassPrelude(module, symbols),
  for (final function in module.functions)
    _functionStub(function.name, HostExecutable.of(function).shape),
  for (final attribute in module.attributes)
    '${attribute.name}: ${attribute.type.annotation}',
  for (final child in module.modules)
    'from . import ${_localModuleName(child)}',
  for (final entry in module.reexports.entries)
    _aliasStub(entry.key, entry.value),
  if (module.all case final all?)
    '__all__ = ${all.map((name) => "'$name'").toList()}',
].join('\n');

Iterable<String> _moduleClassPrelude(
  ExternalModule module,
  Map<String, Object> symbols,
) sync* {
  yield _stubImports;
  if (symbols.values.any((value) => value is ClassType<Object>)) {
    yield 'from typing import Never';
  }
  final prefix = '${module.name}.';
  for (final entry in symbols.entries) {
    if (entry.value case final ClassType<Object> wrapper) {
      if (_isDirectChild(entry.key, prefix)) {
        yield _classStub(wrapper, name: null);
      }
    }
  }
}

bool _isDirectChild(String name, String prefix) =>
    name.startsWith(prefix) && !name.substring(prefix.length).contains('.');
