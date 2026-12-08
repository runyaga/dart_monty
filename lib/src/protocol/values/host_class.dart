part of 'monty_value.dart';

// ---------------------------------------------------------------------------
// Host objects and host functions
// ---------------------------------------------------------------------------
//
// The wrappers that expose a Dart object, a Dart class or a Dart function to
// the sandbox: upstream's `ClassInstance` and `ClassType`
// (pydantic-monty 1.1.0 `class_instance.py`) and a Python callable. They are
// values (C1 q6 (a), API1), so inputs, resumes and containers can hold them,
// and a registered object returned by the sandbox decodes to its wrapper.
// Each session's registry of the wrappers it has sent is HostObjects
// (worker/host_objects.dart).

/// A Dart class as a Python class: its name and its members. Upstream reads
/// both from the class object. Dart has no reflection, so they are given.
final class HostClass<T extends Object> extends _HostClassMembers<T> {
  /// The class [name] and its members.
  const HostClass(
    this.name, {
    this.isDataclass = false,
    super.instance,
    super.attributes,
    super.methods,
    super.construct,
  });

  /// Declares a class with typed constructor and instance members.
  ///
  /// For generated host bindings. Hand-written host classes use the unnamed
  /// constructor.
  factory HostClass.declared(
    String name, {
    required HostType<T> type,
    HostConstructor<T>? constructor,
    List<HostMember<T>> members = const [],
    List<HostAttribute> attributes = const [],
    String? docstring,
    bool isDataclass = false,
  }) {
    final declaration = HostClassDeclaration<T>(
      name,
      type,
      constructor,
      members,
      attributes,
      docstring,
      isDataclass,
    );
    final result = HostClass<T>(
      name,
      isDataclass: isDataclass,
      construct: constructor == null ? null : declaration.construct,
      attributes: {
        for (final item in attributes) item.name: () => item.dartValue,
      },
      instance: (
        fields: {
          for (final member in members)
            if (member.kind == HostMemberKind.field)
              member.name: (self) => declaration.read(self, member),
        },
        properties: {
          for (final member in members)
            if (member.kind == HostMemberKind.property)
              member.name: (self) => declaration.read(self, member),
        },
        methods: {
          for (final member in members)
            if (member.kind == HostMemberKind.method)
              member.name: (self, args, kwargs) =>
                  declaration.call(self, member, args, kwargs),
        },
      ),
    );
    _classDeclarations[result] = declaration;
    return result;
  }

  /// The nominal descriptor, absent for raw classes.
  HostType<T>? get type => _declaration?.type;

  /// The declared constructor.
  HostConstructor<T>? get constructor => _declaration?.constructor;

  /// The immutable declared instance members.
  List<HostMember<T>> get members => _declaration?.members ?? const [];

  /// The immutable declared class attributes.
  List<HostAttribute> get attributes => _declaration?.attributes ?? const [];

  /// The declared class documentation.
  String? get docstring => _declaration?.docstring;

  /// Returns an exposed instance method bound to this receiver.
  // The positional parameter name is fixed by the package export golden.
  // ignore: avoid-shadowing
  ExternalFunction bind(ClassInstance<T> receiver, String name) {
    final declaration = _declaration;
    if (!identical(receiver.classType.value, this) ||
        declaration == null ||
        !receiver.classType.instanceExposure.allowedMethods.exposes(
          name,
        )) {
      HostModuleDeclaration.invalid(
        name,
        'Incompatible or denied receiver view',
      );
    }
    final function = declaration.bind(receiver.value, name);
    HostInvocation.attachReceiver(function, receiver);
    return function;
  }

  /// The Python-visible class name, such as `Point`.
  final String name;

  /// Whether the class is a dataclass in the sandbox.
  final bool isDataclass;
}

final _classDeclarations = Expando<HostClassDeclaration<Object>>();

/// A host function as a value: a Python callable named [name].
///
/// It is sent as a function node carrying [name] and [docstring], as
/// upstream's encoder sends any callable, in `inputs`, a manual resume, an
/// external result or a container. A call from the sandbox dispatches by
/// that name through the session's external functions. [fn] itself is
/// never registered by being sent, as upstream keeps no callable either.
///
/// Input only: a function the sandbox returns decodes to a [MontyString]
/// with its name, so no decoded result holds one. An exhaustive `switch`
/// over a result names it in an arm that throws, for example
/// `StateError('unreachable: ExternalFunction is input-only')`.
///
/// `==` and `hashCode` are identity, as a Python function's.
///
/// This sample uses `example/core/15_host_module.dart`.
///
/// ```dart
/// final tools = ExternalModule({
///   'add': ExternalFunction('add', (arguments, keywords) {
///     if (arguments case [final MontyInt left, final MontyInt right]) {
///       return MontyInt(left.value + right.value);
///     }
///     throw const ExternalException(
///       PythonException.typeError,
///       'add() takes two integers',
///     );
///   }),
/// });
/// await Monty.withPool((pool) => pool.withSession(
///   (session) => session.feedRun(r'''
/// import tools
/// tools.add(2, 3)
/// '''),
///   externalModules: {'tools': .module(tools)},
/// ));
/// ```
final class ExternalFunction extends MontyValue {
  /// Stores the callback for conversion and validation during invocation.
  const ExternalFunction(
    this.name,
    FutureOr<Object?> Function(
      List<MontyValue> args,
      Map<String, MontyValue> kwargs,
    )
    fn, {
    this.docstring,
  }) : _callback = fn;

  /// The name the sandbox calls it by.
  final String name;

  /// Converts callback results, including null, during invocation.
  FutureOr<MontyValue> Function(
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  )
  get fn => _hostCallbacks[this] ??= _parityAdapter(_callback);

  /// Its `__doc__`, if any.
  final String? docstring;

  final FutureOr<Object?> Function(
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  )
  _callback;

  /// The function itself.
  @override
  FutureOr<MontyValue> Function(List<MontyValue>, Map<String, MontyValue>)
  toDart() => dartValue;

  @override
  FutureOr<MontyValue> Function(List<MontyValue>, Map<String, MontyValue>)
  get dartValue => _wrappedValue(this);

  @override
  String toString() => 'ExternalFunction($name)';

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'function',
    'name': name,
    'docstring': docstring,
  };
}

/// A method read as an attribute, as `getattr` returns a bound method or a
/// classmethod, sent into the sandbox as a function
/// named [name], as upstream's encoder sends any callable. Made only by the
/// wrappers. A host's `convertValue` hook receives one for a method
/// attribute, as upstream's `convert_value` receives the bound method (a
/// Dart closure has no `__name__`, so the name travels with it).
final class BoundMethod {
  /// The method read under [name].
  const BoundMethod._(this.name, this._function, this._receiver);

  final MontyValue _receiver;

  /// The attribute name it was read under.
  final String name;

  /// The method, its receiver bound.
  final FutureOr<Object?> Function(
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  )
  _function;
}

/// A class-level method: a classmethod or staticmethod upstream.
typedef _HostMethod =
    FutureOr<Object?> Function(
      List<MontyValue> args,
      Map<String, MontyValue> kwargs,
    );

/// The instance members of a [HostClass] (`instance:`).
typedef _Members<T> = ({
  Map<String, Object? Function(T self)> fields,
  Map<String, Object? Function(T self)> properties,
  Map<
    String,
    FutureOr<Object?> Function(
      T self,
      List<MontyValue> args,
      Map<String, MontyValue> kwargs,
    )
  >
  methods,
});

/// Selects which members a host class or instance exposes to Python.
@immutable
final class ExposurePolicy {
  /// Exposes every public member supported by the policy field.
  const ExposurePolicy.allPublic() : _all = true, _names = null;

  /// Exposes the supplied names, copied at construction.
  ExposurePolicy.named(Iterable<String> names)
    : _all = false,
      _names = List.unmodifiable(names);

  /// Exposes no members.
  const ExposurePolicy.none() : _all = false, _names = null;

  final bool _all;
  final List<String>? _names;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExposurePolicy &&
          _all == other._all &&
          _sameNames(_names, other._names);

  @override
  int get hashCode =>
      Object.hash(_all, _names == null ? null : Object.hashAll(_names));

  @override
  String toString() => switch ((_all, _names)) {
    (true, _) => 'ExposurePolicy.allPublic()',
    (false, null) => 'ExposurePolicy.none()',
    (false, final names?) => 'ExposurePolicy.named($names)',
  };
}

/// Internal exposure queries for declaration projections.
extension ExposurePolicyInternal on ExposurePolicy {
  /// Whether the policy exposes a public member or an explicitly named member.
  bool exposes(String name) =>
      _all ? !name.startsWith('_') : (_names?.contains(name) ?? false);
}

const ListEquality<String> _nameEquality = ListEquality<String>();

bool _sameNames(List<String>? left, List<String>? right) =>
    _nameEquality.equals(left, right);

/// Exposure policies for class attributes, instance attributes and methods.
@immutable
final class ExposurePolicies {
  /// Exposes only the members named by these policies.
  const ExposurePolicies({
    this.eagerAttrs = const ExposurePolicy.none(),
    this.lazyAttrs = const ExposurePolicy.none(),
    this.allowedMethods = const ExposurePolicy.none(),
  });

  /// The attributes sent when the class or instance crosses the boundary.
  final ExposurePolicy eagerAttrs;

  /// The attributes read from the host on demand. A lazy read of a method
  /// name returns the method even when [allowedMethods] denies it, as
  /// upstream's `getattr` does.
  final ExposurePolicy lazyAttrs;

  /// The methods Python may call.
  final ExposurePolicy allowedMethods;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ExposurePolicies &&
          eagerAttrs == other.eagerAttrs &&
          lazyAttrs == other.lazyAttrs &&
          allowedMethods == other.allowedMethods;

  @override
  int get hashCode => Object.hash(eagerAttrs, lazyAttrs, allowedMethods);

  @override
  String toString() =>
      'ExposurePolicies(eagerAttrs: $eagerAttrs, lazyAttrs: $lazyAttrs, '
      'allowedMethods: $allowedMethods)';
}

typedef _Policies = ({
  Object? eagerAttrs,
  Object? lazyAttrs,
  Object? allowedMethods,
});

/// Copies policy names into the wrapper's send order or membership sets.
_Policies _normalized(ExposurePolicies policies) => (
  eagerAttrs: _normalize(_rawPolicy(policies.eagerAttrs), List.unmodifiable),
  lazyAttrs: _normalize(_rawPolicy(policies.lazyAttrs), Set.unmodifiable),
  allowedMethods: _normalize(
    _rawPolicy(policies.allowedMethods),
    Set.unmodifiable,
  ),
);

Object? _rawPolicy(ExposurePolicy policy) => switch (policy) {
  ExposurePolicy(_all: true) => 'all',
  ExposurePolicy(:final _names) => _names,
};

ExposurePolicies _typedPolicies(_Policies policies) => ExposurePolicies(
  eagerAttrs: _typedPolicy(policies.eagerAttrs),
  lazyAttrs: _typedPolicy(policies.lazyAttrs),
  allowedMethods: _typedPolicy(policies.allowedMethods),
);

ExposurePolicy _typedPolicy(Object? policy) => switch (policy) {
  null => const ExposurePolicy.none(),
  'all' => const ExposurePolicy.allPublic(),
  final Iterable<String> names => ExposurePolicy.named(names),
  _ => throw StateError('Unknown normalized exposure policy: $policy'),
};

Object? _normalize(
  Object? policy,
  Iterable<String> Function(Iterable<String>) collect,
) {
  if (policy == null || policy == 'all') return policy;

  return switch (policy) {
    final Iterable<String> names => collect(names),
    _ => throw StateError('Unknown exposure policy: $policy'),
  };
}

/// Whether [policy] exposes [name].
bool _allows(Object? policy, String name) =>
    policy == 'all' || (policy is Iterable<String> && policy.contains(name));

/// The names an eager [policy] sends, given the public names `'all'` means.
Iterable<String> _eagerNames(Object? policy, Iterable<String> all) =>
    switch (policy) {
      'all' => all.where((n) => !n.startsWith('_')),
      final Iterable<String> names => names,
      _ => const [],
    };

/// The `AttributeError` a denied or missing member raises.
ExternalException _noAttribute(String owner, String name) =>
    ExternalException(.attributeError, "$owner has no attribute '$name'");

/// Default ids stay stable across sessions without retaining the [HostClass].
final Expando<String> _typeIds = Expando<String>('HostClass default ids');

final Random _random = Random.secure();

/// A random (version 4) uuid, canonical and lowercase: version digit 4,
/// variant digit 8 to b.
String _uuid4() {
  final hex = [
    for (var i = 0; i < 32; i++)
      switch (i) {
        12 => 4,
        16 => _random.nextInt(4) + 8,
        _ => _random.nextInt(16),
      }.toRadixString(16),
  ].join();

  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

final RegExp _canonicalUuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

String _checkedId(String id) {
  if (!_canonicalUuid.hasMatch(id)) {
    throw ArgumentError.value(id, 'id', 'not a uuid');
  }

  return id.toLowerCase();
}

/// Upstream's `ClassType`: exposes a class to the sandbox.
///
/// `policies` expose the class itself: its constants (`attributes:`)
/// and its classmethods (`methods:`). With `init` the sandbox may
/// call the class. The call is a `__call__` method call, built by
/// `construct:`, and the instance crosses back wrapped with
/// `instancePolicies`. `convertValue` transforms every value that crosses
/// from the class or from an instance that carries it.
///
/// A [MontyValue]: a class the sandbox returns decodes to the [ClassType]
/// registered under its id, and [dartValue] is [value]. `==` and `hashCode`
/// are identity (`host-wrapper-identity-eq`).
// Divergence: C-9: ClassType equality and hashing use identity because Dart wrappers retain host object identity (upstream crates/monty-python/python/pydantic_monty/class_instance.py:214 at 1.5.0)
final class ClassType<T extends Object> extends MontyValue {
  /// Exposes [value]. Without [id] the class's process-wide id is used,
  /// made on first use.
  ///
  /// Each policy uses [ExposurePolicy.allPublic], [ExposurePolicy.named] or
  /// [ExposurePolicy.none].
  ClassType(
    this.value, {
    ExposurePolicies policies = const ExposurePolicies(),
    bool init = false,
    ExposurePolicies instancePolicies = const ExposurePolicies(),
    Object? Function(String name, Object? value)? convertValue,
    String? id,
  }) : id = _classViewId(value, id),
       _policies = _normalized(policies),
       _init = init,
       _instancePolicies = _normalized(instancePolicies),
       _convert = _classConversion(value, init, convertValue);

  /// The class.
  final HostClass<T> value;

  /// The class's identity in the sandbox, a canonical lowercase uuid.
  final String id;

  /// What the class itself exposes.
  final _Policies _policies;

  /// Whether sandbox code may instantiate the class. Host-side only: it
  /// never crosses the wire.
  final bool _init;

  /// The policies of each instance the sandbox constructs.
  final _Policies _instancePolicies;

  final Object? Function(String name, Object? value)? _convert;

  @override
  HostClass<T> toDart() => dartValue;

  @override
  HostClass<T> get dartValue => _wrappedValue(this);

  @override
  String toString() => 'ClassType(${value.name}, id: $id)';

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'host_class',
    'name': value.name,
    'id': id,
  };

  /// The class constants sent with the class: `'all'` sends every public
  /// one, a list exactly those, each through `convertValue`.
  ///
  /// `'all'` skips a constant that holds a function, as upstream's
  /// `_is_class_machinery` skips callables. A name listed explicitly is
  /// read whatever it holds.
  Map<String, Object?> _eagerAttributes({bool cache = false}) =>
      _readEagerAttributes(this, () {
        final all = _policies.eagerAttrs == 'all';

        return _convertAll(this, [
          for (final name in _eagerNames(
            _policies.eagerAttrs,
            value._attributes.keys,
          ))
            if (_exposedAttribute(name) case final read
                when !all || read is! BoundMethod)
              (name, read),
        ]);
      }, cache: cache || value._declaration != null);

  /// A lazy class attribute. Raises `AttributeError` when [name] is not
  /// exposed.
  Object? _lookupLazyAttr(String name) {
    if (!_allows(_policies.lazyAttrs, name)) throw _error(name);

    return _convertValue(name, _exposedAttribute(name));
  }

  /// Calls the class: `__call__` constructs, any other name is a
  /// classmethod allowed by `policies`.
  FutureOr<Object?> _callMethod(
    String name,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    if (name == '__call__') return _construct(args, kwargs);
    final method = _classMethod(this, name);
    if (method == null || !_policyExposes(_policies.allowedMethods, name)) {
      throw _error(name);
    }

    return _converted(this, name, method(args, kwargs));
  }

  /// Builds an instance for the sandbox, checking `init` on every call, and
  /// wraps it with `instancePolicies` and this class.
  ClassInstance<T> _construct(
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    final build = value._construct;
    if (!_init || build == null) {
      throw ExternalException(
        PythonException.typeError,
        "cannot instantiate host class '${value.name}'",
      );
    }

    return ClassInstance(
      build(args, kwargs),
      classType: this,
      policies: _typedPolicies(_instancePolicies),
    );
  }

  /// The hook: [item] as it crosses for member [name]. Unchanged by
  /// default.
  Object? _convertValue(String name, Object? item, {Object? receiver}) =>
      _convertDeclaredValue(this, name, item, receiver ?? this);

  /// What `getattr` on the class finds: a constant, else a classmethod,
  /// else an instance method (the plain function, sent by name).
  Object? _attribute(String name) => switch (value._attributes[name]) {
    final read? => _named(this, name, read()),
    null => _classMethodAttribute(this, name),
  };

  /// An instance method read from the class has no receiver. It is never
  /// called through the class, whose method calls are classmethods only.
  ExternalException _unbound(String name) => ExternalException(
    PythonException.typeError,
    "unbound method '${value.name}.$name' needs an instance",
  );

  ExternalException _error(String name) =>
      _noAttribute("type object '${value.name}'", name);
}

/// Upstream's `ClassInstance`: exposes a host object to the sandbox.
///
/// The sandbox routes lazy attribute reads and method calls back to
/// [value] by [id], and a result that is the instance decodes to this
/// wrapper. [classType] is the instance's class as the sandbox sees it
/// (`type(x)`), and its constants cross with every crossing of the
/// instance.
///
/// A [MontyValue]: an instance the sandbox returns decodes to the
/// [ClassInstance] registered under its id (upstream returns the object
/// itself, carried by the wrapper as [value]), and [dartValue] is [value].
/// `==` and `hashCode` are identity (`host-wrapper-identity-eq`).
// Divergence: C-9: ClassInstance equality and hashing use identity because Dart wrappers retain host object identity (upstream crates/monty-python/python/pydantic_monty/class_instance.py:162 at 1.5.0)
final class ClassInstance<T extends Object> extends MontyValue {
  /// Exposes [value] as an instance of [classType]. Without [id] a random
  /// one is made.
  ///
  /// Each policy uses [ExposurePolicy.allPublic], [ExposurePolicy.named] or
  /// [ExposurePolicy.none].
  ClassInstance(
    this.value, {
    required this.classType,
    ExposurePolicies? policies,
    // Public callers outside dart_monty/lib pass this parameter.
    // ignore: never-passed-parameters
    String? id,
  }) : id = id == null ? _uuid4() : _checkedId(id),
       _policies = _instanceViewPolicies(classType, policies);

  /// The instance.
  final T value;

  /// The instance's class.
  final ClassType<T> classType;

  /// The instance's identity in the sandbox, a canonical lowercase uuid.
  final String id;

  /// What the instance exposes.
  final _Policies _policies;

  @override
  T toDart() => dartValue;

  @override
  T get dartValue => _wrappedValue(this);

  @override
  String toString() => 'ClassInstance(${classType.value.name}, id: $id)';

  @override
  Map<String, Object?> _toJson() => {
    '__type': 'host_instance',
    'class': classType.value.name,
    'id': id,
  };

  _Members<T> get _members => classType.value._instance;

  /// The attributes sent with the instance: `'all'` sends every public
  /// field, a list exactly those names, each through `convertValue`.
  Map<String, Object?> _eagerAttributes({bool cache = false}) =>
      _instanceAttributes(this, cache);

  /// A lazy attribute. Raises `AttributeError` when [name] is not exposed. Any
  /// other throw is raised in the sandbox.
  Object? _lookupLazyAttr(String name) {
    if (!classType._policyExposes(_policies.lazyAttrs, name)) {
      throw _error(name);
    }

    return _convertValue(name, _exposedAttribute(name));
  }

  /// Calls method [name] on [value]. `__call__` is always refused on an
  /// instance, and upstream refuses it with CPython's `TypeError`, not
  /// with an `AttributeError`
  /// (`up/crates/monty-python/python/pydantic_monty/class_instance.py:109`).
  /// Under `'all'` only the class's methods qualify. A name
  /// granted explicitly calls whatever the attribute holds, as upstream
  /// calls what `getattr` returns.
  FutureOr<Object?> _callMethod(
    String name,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    final policy = _policies.allowedMethods;
    // The refusal comes before the policy is consulted: upstream raises
    // `TypeError` for `__call__` even when the policy allows every
    // method, since whether the object is callable is the host's answer.
    if (name == '__call__') {
      throw ExternalException(
        PythonException.typeError,
        "'${classType.value.name}' object is not callable",
      );
    }
    if (!classType._policyExposes(policy, name)) {
      throw _error(name);
    }
    // Under 'all' only a method the class defines qualifies; what is
    // called is still what the attribute resolves to.
    if (policy == 'all' && _method(name) == null) throw _error(name);

    return _converted(this, name, _callable(name)(args, kwargs));
  }

  /// Converts [item] through the class hook.
  Object? _convertValue(String name, Object? item) =>
      classType._convertValue(name, item, receiver: this);

  /// A method defined on the class: an instance method bound to [value],
  /// or a classmethod or staticmethod, as `getattr` finds them.
  _HostMethod? _method(String name) => switch (_members.methods[name]) {
    final m? => (args, kwargs) => m(value, args, kwargs),
    null => _classMethod(classType, name),
  };

  /// The attribute [name] as a callable: a method it holds, or
  /// `TypeError` for any other value.
  _HostMethod _callable(String name) => switch (_attribute(name)) {
    BoundMethod(_function: final function) => function,
    final _HostMethod m => m,
    final other => throw ExternalException(
      PythonException.typeError,
      "'${_typeName(other)}' object is not callable",
    ),
  };

  /// What `getattr` on the instance finds: its own data first, then its
  /// methods (bound), then its class's constants.
  Object? _attribute(String name) {
    final read = _members.fields[name] ?? _members.properties[name];
    if (read != null) return _named(this, name, read(value));
    if (_method(name) case final method?) {
      return BoundMethod._(name, method, this);
    }
    final constant = classType.value._attributes[name];

    return _named(this, name, (constant ?? (throw _error(name)))());
  }

  ExternalException _error(String name) =>
      _noAttribute("'${classType.value.name}' object", name);
}

Object? _originalMemberValue(
  Object? item,
  Object? converted,
  Object receiver,
) =>
    item is BoundMethod &&
        converted is BoundMethod &&
        identical(converted._receiver, receiver)
    ? converted
    : item;

Object _classMethodAttribute<T extends Object>(
  ClassType<T> type,
  String name,
) => switch (_classMethod(type, name)) {
  final method? => BoundMethod._(name, method, type),
  null when type.value._instance.methods.containsKey(name) => BoundMethod._(
    name,
    (args, kwargs) => throw type._unbound(name),
    type,
  ),
  null => throw type._error(name),
};

/// [raw], every value read first, then each through [wrapper]'s hook, as
/// upstream's `get_eager_attrs` reads them all before converting: a name
/// listed twice is read and converted twice, and the later value is kept.
Map<String, Object?> _convertAll(Object wrapper, List<(String, Object?)> raw) =>
    {
      for (final (key, value) in raw)
        key: switch (wrapper) {
          ClassInstance() => wrapper._convertValue(key, value),
          ClassType() => wrapper._convertValue(key, value),
          _ => value,
        },
    };

/// [result] through [wrapper]'s hook once it is known: a future's value
/// after it completes.
FutureOr<Object?> _converted(
  Object wrapper,
  String name,
  FutureOr<Object?> result,
) {
  Object convert(Object? v) => _methodResult(switch (wrapper) {
    ClassInstance() => wrapper._convertValue(name, v),
    ClassType() => wrapper._convertValue(name, v),
    _ => v,
  });

  return result is Future<Object?> ? _later(result, convert) : convert(result);
}

/// [result]'s value through [convert], once it completes: the hook sees the
/// resolved value, never the future (upstream's `_convert_awaited`).
Future<Object> _later(
  Future<Object?> result,
  Object Function(Object?) convert,
) async => convert(await result);

Object _methodResult(Object? value) => value ?? const MontyNone();

/// The Python type name of a value a host attribute holds.
String _typeName(Object? value) => switch (value) {
  ClassInstance(:final classType) => classType.value.name,
  MontyInt() || MontyBigInt() => 'int',
  MontyFloat() => 'float',
  MontyDecimal() => 'decimal.Decimal',
  MontyString() => 'str',
  MontyBool() => 'bool',
  MontyNone() || null => 'NoneType',
  _ => _otherTypeName(value),
};

String _otherTypeName(Object value) => switch (value) {
  MontyList() => 'list',
  MontyTuple() => 'tuple',
  MontyDict() => 'dict',
  MontySet() => 'set',
  ClassType() => 'type',
  _ => 'object',
};

/// [value], a function held by attribute [name] named after it, so it
/// crosses as a function as upstream sends any callable (a Dart closure has
/// no `__name__`. The attribute name stands in).
Object? _named(MontyValue receiver, String name, Object? value) =>
    value is _HostMethod ? BoundMethod._(name, value, receiver) : value;

T _wrappedValue<T extends Object>(Object wrapper) =>
    (switch (wrapper) {
          ClassInstance(:final value) => value,
          ClassType(:final value) => value,
          ExternalFunction(:final fn) => fn,
          _ => wrapper,
        })
        as T;

final _eagerReadKey = Object();

const _inheritEagerReads = Object();

typedef _EagerReadContext = ({
  Object? owner,
  bool writing,
  Map<Object?, _EagerReads> checkouts,
  _EagerReads reads,
});

R _withEagerReads<R>(R Function() read) =>
    _runWithEagerReads(read, _inheritEagerReads, false);

R _runWithEagerReads<R>(R Function() read, Object? owner, bool forWrite) {
  final enclosing = Zone.current[_eagerReadKey] as _EagerReadContext?;
  final checkout = identical(owner, _inheritEagerReads)
      ? enclosing?.owner
      : owner;
  if (!forWrite && enclosing != null && identical(enclosing.owner, checkout)) {
    return read();
  }
  final context = _eagerReadContext(checkout, enclosing, forWrite);
  try {
    return runZoned(read, zoneValues: {_eagerReadKey: context});
  } on Object {
    context.checkouts.remove(checkout);
    rethrow;
  }
}

_EagerReadContext _eagerReadContext(
  Object? owner,
  _EagerReadContext? enclosing,
  bool forWrite,
) {
  final checkouts = forWrite
      ? Map<Object?, _EagerReads>.identity()
      : enclosing?.checkouts ?? Map<Object?, _EagerReads>.identity();
  final reads = checkouts.putIfAbsent(owner, _EagerReads.new);
  if (forWrite && enclosing != null && !enclosing.writing) {
    _consumeEagerReads(reads, enclosing.checkouts[owner]);
  }
  return (
    owner: owner,
    writing: forWrite || (enclosing?.writing ?? false),
    checkouts: checkouts,
    reads: reads,
  );
}

void _consumeEagerReads(_EagerReads reads, _EagerReads? validated) {
  if (validated == null) return;
  // A write consumes pending validation snapshots from its checkout.
  reads.attributes.addAll(validated.attributes);
  validated.attributes.clear();
}

final class _EagerReads {
  final attributes = Map<Object, Map<String, Object?>>.identity();
}

R _readInEagerScope<R>(
  R Function() read,
  Object? owner,
  bool forWrite,
  Object? Function(Object? Function())? checkout,
) {
  var checkoutOwner = owner;
  if (checkout != null) {
    // Snapshot ownership follows the checkout without entering its dispatch.
    checkout(() {
      checkoutOwner =
          (Zone.current[_eagerReadKey] as _EagerReadContext?)?.owner;
      return null;
    });
  }
  return _runWithEagerReads(read, checkoutOwner, forWrite);
}

Map<String, Object?> _readEagerAttributes(
  Object wrapper,
  Map<String, Object?> Function() read, {
  required bool cache,
}) => _withEagerReads(() {
  final context = (Zone.current[_eagerReadKey] as _EagerReadContext).reads;
  final existing = context.attributes[wrapper];
  if (existing != null) return existing;
  if (!cache) return read();
  final result = <String, Object?>{};
  // Publish the snapshot before getters so recursive reads reuse it.
  context.attributes[wrapper] = result;
  result.addAll(read());

  return result;
});

/// [ClassType]'s dispatch members, which the session calls. The public show
/// list leaves this extension out.
extension ClassTypeInternal<T extends Object> on ClassType<T> {
  /// The eager class attributes, converted.
  Map<String, Object?> eagerAttributes({bool cache = false}) =>
      _eagerAttributes(cache: cache);

  /// A lazy class attribute by [name].
  Object? lookupLazyAttr(String name) => _lookupLazyAttr(name);

  /// A call on the class: `__call__` constructs, else a classmethod.
  FutureOr<Object?> callMethod(
    String name,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    if (isDeclaredHostWrapper(this)) HostInvocation.checkReceiver(this);
    return _callMethod(name, args, kwargs);
  }
}

/// [ClassInstance]'s dispatch members, which the session calls. The public
/// show list leaves this extension out.
extension ClassInstanceInternal<T extends Object> on ClassInstance<T> {
  /// The eager instance attributes, converted.
  Map<String, Object?> eagerAttributes({bool cache = false}) =>
      _eagerAttributes(cache: cache);

  /// A lazy instance attribute by [name].
  Object? lookupLazyAttr(String name) => _lookupLazyAttr(name);

  /// A method call on the instance.
  FutureOr<Object?> callMethod(
    String name,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    if (isDeclaredHostWrapper(this)) HostInvocation.checkReceiver(this);
    return _callMethod(name, args, kwargs);
  }
}

/// [ExternalFunction]'s dispatch members, which the session calls. The
/// public show list leaves this extension out.
extension ExternalFunctionInternal on ExternalFunction {
  /// The callback before result conversion.
  FutureOr<Object?> Function(
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  )
  get callback => _callback;
}

/// Stores host class members without exposing them to callers.
abstract class _HostClassMembers<T extends Object> {
  /// Stores the members and constructor of a host class.
  const _HostClassMembers({
    ({
      Map<String, Object? Function(T self)> fields,
      Map<String, Object? Function(T self)> properties,
      Map<
        String,
        FutureOr<Object?> Function(
          T self,
          List<MontyValue> args,
          Map<String, MontyValue> kwargs,
        )
      >
      methods,
    })
    instance = const (
      fields: <String, Never>{},
      properties: <String, Never>{},
      methods: <String, Never>{},
    ),
    Map<String, Object? Function()> attributes = const {},
    Map<
          String,
          FutureOr<Object?> Function(
            List<MontyValue> args,
            Map<String, MontyValue> kwargs,
          )
        >
        methods =
        const {},
    T Function(List<MontyValue> args, Map<String, MontyValue> kwargs)?
    construct,
  }) : _instance = instance,
       _attributes = attributes,
       _methods = methods,
       _construct = construct;

  /// The members of each instance, by name: what upstream reads with
  /// `getattr` on an instance.
  ///
  /// - `fields`: the instance's data, a dataclass's fields or `__dict__`:
  ///   what an eager `'all'` policy sends.
  /// - `properties`: computed attributes, `@property` upstream: readable by
  ///   name, never sent by an eager `'all'`.
  /// - `methods`: the methods defined on the class, each called with its
  ///   receiver: what an `'all'` method policy allows.
  final ({
    Map<String, Object? Function(T self)> fields,
    Map<String, Object? Function(T self)> properties,
    Map<
      String,
      FutureOr<Object?> Function(
        T self,
        List<MontyValue> args,
        Map<String, MontyValue> kwargs,
      )
    >
    methods,
  })
  _instance;

  /// The class constants: what an eager `'all'` sends with the class.
  final Map<String, Object? Function()> _attributes;

  /// The classmethods and staticmethods, the only methods callable on the
  /// class.
  final Map<
    String,
    FutureOr<Object?> Function(
      List<MontyValue> args,
      Map<String, MontyValue> kwargs,
    )
  >
  _methods;

  /// Builds an instance for `__call__` from the call's arguments. A class
  /// without one cannot be instantiated from the sandbox.
  final T Function(List<MontyValue> args, Map<String, MontyValue> kwargs)?
  _construct;
}

/// Leaves callback result conversion to the session writer.
FutureOr<Object?> callHostFunctionForDispatch(
  ExternalFunction function,
  List<MontyValue> args,
  Map<String, MontyValue> kwargs,
) => function._callback(args, kwargs);

/// Converts an ordinary callback result before session writer validation.
@internal
Object convertHostValue(
  Object? result, {
  required Map<Object, MontyValue> converted,
  ({int Function(MontyValue) emit, bool defer})? ordered,
}) => _mainHostConversion(result, converted, ordered);

Object _mainHostConversion(
  Object? result,
  Map<Object, MontyValue> converted,
  ({int Function(MontyValue) emit, bool defer})? ordered,
) {
  if (ordered?.defer ?? false) {
    return _mainHostAttributeSteps(result, converted).iterator;
  }

  return result is BoundMethod
      ? result
      : _mainParityValue(
          result,
          validate: ordered != null,
          converted: converted,
          emit: ordered?.emit,
        );
}

final _hostCallbacks =
    Expando<
      FutureOr<MontyValue> Function(List<MontyValue>, Map<String, MontyValue>)
    >();

/// Receiver metadata used by checkout serialization.
@internal
extension BoundMethodInternal on Object {
  /// The wrapper that supplies this method.
  MontyValue get receiver => (this as BoundMethod)._receiver;

  /// The receiver registration key.
  String get receiverId =>
      _idOf(this is BoundMethod ? (this as BoundMethod)._receiver : this);
}

extension<T extends Object> on HostClass<T> {
  HostClassDeclaration<T>? get _declaration =>
      _classDeclarations[this] as HostClassDeclaration<T>?;
}

Object? _convertDeclaredValue<T extends Object>(
  ClassType<T> wrapper,
  String name,
  Object? item,
  Object receiver,
) {
  final convert = wrapper._convert;
  final converted = convert == null ? item : convert(name, item);
  final declaration = wrapper.value._declaration;
  final encoded =
      declaration?.convert(
        name,
        converted,
        original: _originalMemberValue(item, converted, receiver),
      ) ??
      converted;
  if (encoded is BoundMethod) return encoded;
  if (declaration != null && _returnsClass(declaration, name)) {
    return ClassInstance(
      (converted ?? (throw StateError('Missing class method result'))) as T,
      classType: wrapper,
    );
  }
  return encoded;
}

bool _returnsClass<T extends Object>(
  HostClassDeclaration<T> declaration,
  String name,
) => declaration.members.any(
  (member) =>
      member.name == name &&
      member.kind == HostMemberKind.classMethod &&
      HostClassDeclaration.sameClassResult(
        member.shape?.result,
        declaration.type,
      ),
);

extension<T extends Object> on ClassType<T> {
  Object? _exposedAttribute(String name) {
    if (value.type != null &&
        (_declaredMethod(name) != null ||
            value._instance.methods.containsKey(name)) &&
        !classExposure.allowedMethods.exposes(name)) {
      throw _error(name);
    }

    return _attribute(name);
  }

  _HostMethod? _declaredMethod(String name) {
    final declaration = value._declaration;
    if (declaration == null) return null;
    for (final member in declaration.members) {
      if (member.name == name &&
          (member.kind == HostMemberKind.classMethod ||
              member.kind == HostMemberKind.staticMethod)) {
        return (args, kwargs) =>
            declaration.callClass(this, member, args, kwargs);
      }
    }
    return null;
  }
}

extension<T extends Object> on ClassInstance<T> {
  Object? _exposedAttribute(String name) {
    if (classType.value.type != null) {
      final data =
          _members.fields.containsKey(name) ||
          _members.properties.containsKey(name);
      if (!data) {
        if (_method(name) != null) {
          if (!_typedPolicy(_policies.allowedMethods).exposes(name)) {
            throw _error(name);
          }
        } else if (!classType.classExposure.lazyAttrs.exposes(name) &&
            !classType.classExposure.eagerAttrs.exposes(name)) {
          throw _error(name);
        }
      }
    }

    return _attribute(name);
  }
}

String _classViewId(HostClass<Object> value, String? id) {
  if (id != null) return _checkedId(id);
  return value.type == null ? (_typeIds[value] ??= _uuid4()) : _uuid4();
}

Object? Function(String, Object?)? _classConversion(
  HostClass<Object> value,
  bool init,
  Object? Function(String, Object?)? convert,
) {
  if (value.type != null && init && value.constructor == null) {
    HostModuleDeclaration.invalid(value.name, 'Missing declared constructor');
  }
  return convert;
}

_Policies _instanceViewPolicies(
  ClassType<Object> type,
  ExposurePolicies? policies,
) {
  final normalized = _normalized(
    policies ??
        (type.value.type == null
            ? const ExposurePolicies()
            : _typedPolicies(type._instancePolicies)),
  );
  _checkInstancePolicies(type, policies);
  return normalized;
}

void _checkInstancePolicies(
  ClassType<Object> type,
  ExposurePolicies? policies,
) {
  if (type.value.type != null &&
      policies != null &&
      policies != _typedPolicies(type._instancePolicies)) {
    HostModuleDeclaration.invalid(
      type.value.name,
      'Instance policy differs from class view',
    );
  }
}

Map<String, Object?> _instanceEagerAttributes<T extends Object>(
  ClassInstance<T> wrapper,
) => _convertAll(wrapper, [
  for (final name in _eagerNames(
    wrapper._policies.eagerAttrs,
    wrapper._members.fields.keys,
  ))
    (name, wrapper._exposedAttribute(name)),
]);

extension on ClassType<Object> {
  bool _policyExposes(Object? policy, String name) => value.type == null
      ? _allows(policy, name)
      : _typedPolicy(policy).exposes(name);
}

/// Declared class metadata consumed by checkout and serialization.
@internal
extension ClassTypeDeclarationInternal<T extends Object> on ClassType<T> {
  /// Whether this view permits construction.
  bool get allowsConstruction => _init;

  /// The instance exposure used by declaration projections.
  ExposurePolicies get instanceExposure => _typedPolicies(_instancePolicies);

  /// The class exposure used by declaration projections.
  ExposurePolicies get classExposure => _typedPolicies(_policies);

  /// The declared signatures consumed by checkout and member hint projection.
  Iterable<HostCallableShape> get declarationShapes =>
      value._declaration?.shapes ?? const [];

  /// Shares validated eager attribute snapshots per checkout and serialization.
  static R withEagerReads<R>(
    R Function() read, {
    Object? owner = _inheritEagerReads,
  }) => _readInEagerScope(read, owner, false, null);
}

/// Gives one arena write its own snapshots inside [checkout]'s owner.
R withArenaWriteReads<R>(
  R Function() read, {
  required Object? Function(Object? Function())? checkout,
}) => _readInEagerScope(read, _inheritEagerReads, true, checkout);

Map<String, Object?> _instanceAttributes<T extends Object>(
  ClassInstance<T> wrapper,
  bool cache,
) => _readEagerAttributes(
  wrapper,
  () => _instanceEagerAttributes(wrapper),
  cache: cache || wrapper.classType.value._declaration != null,
);

_HostMethod? _classMethod<T extends Object>(
  ClassType<T> wrapper,
  String name,
) => wrapper._declaredMethod(name) ?? wrapper.value._methods[name];

String _idOf(Object wrapper) => wrapper is ClassInstance<Object>
    ? wrapper.id
    : (wrapper as ClassType<Object>).id;
