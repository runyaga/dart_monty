part of 'host_default.dart';

/// The explicit Python member category.
enum HostMemberKind {
  /// An eager data attribute.
  field,

  /// A lazy computed attribute.
  property,

  /// An instance method.
  method,

  /// A class method.
  classMethod,

  /// A static method.
  staticMethod,
}

/// A constructor with a validated signature and typed implementation.
final class HostConstructor<R> {
  const HostConstructor._(this._function);
  final ExternalFunction _function;

  /// The constructor argument and result descriptors.
  HostCallableShape get shape => HostExecutable.of(_function).shape;

  /// The constructor documentation.
  String? get docstring => _function.docstring;
}

/// A typed instance member with immutable declaration metadata.
final class HostMember<T extends Object> {
  const HostMember._(
    this.name,
    this.kind,
    this._receiver,
    this.shape,
    this.valueType,
    this.parameter,
    this.docstring,
    this._get,
    this._method, {
    ExternalFunction Function(ClassType<T>)? classMethod,
  }) : _classMethod = classMethod;

  /// Declares an eager data attribute.
  static HostMember<T> field<T extends Object, V>(
    String name,
    HostType<V> type,
    V Function(T) get,
  ) {
    if (!isValidIdentifier(name)) {
      HostModuleDeclaration.invalid(name, 'Invalid member name');
    }
    _checkType<V>(type, name);
    return HostMember._(
      name,
      HostMemberKind.field,
      null,
      null,
      type,
      null,
      null,
      get,
      null,
    );
  }

  /// Declares a lazy computed attribute.
  static HostMember<T> property<T extends Object, V>(
    String name,
    HostType<V> type,
    V Function(T) get,
  ) {
    final field = HostMember.field(name, type, get);
    return HostMember._(
      name,
      HostMemberKind.property,
      null,
      null,
      field.valueType,
      null,
      null,
      get,
      null,
    );
  }

  /// Retains a constructor parameter as an eager field declaration.
  static HostMember<T> fieldParameter<T extends Object, V>(
    HostParameter<V> parameter,
    V Function(T) get,
  ) {
    _checkFieldParameter(parameter);
    if (parameter.kind != HostParameterKind.positionalOrKeyword) {
      HostModuleDeclaration.invalid(
        parameter.name,
        'Expected positional-or-keyword field',
      );
    }
    return HostMember._(
      parameter.name,
      HostMemberKind.field,
      null,
      null,
      parameter.type,
      parameter,
      null,
      get,
      null,
    );
  }

  /// The local member name.
  final String name;

  /// The Python member category.
  final HostMemberKind kind;

  /// The callable shape, also available to the member hint projection.
  final HostCallableShape? shape;

  /// The field descriptor.
  final HostType<Object?>? valueType;

  /// The shared constructor parameter, when supplied.
  final HostParameter<Object?>? parameter;

  /// The member documentation.
  final String? docstring;
  final HostType<T>? _receiver;
  final Object? Function(T)? _get;
  final ExternalFunction Function(T)? _method;
  final ExternalFunction Function(ClassType<T>)? _classMethod;
}

/// Internal validated class metadata and wrapper adapters.
final class HostClassDeclaration<T extends Object> {
  /// Validates class membership without executing callbacks.
  HostClassDeclaration(
    this._name,
    this.type,
    this.constructor,
    List<HostMember<T>> members,
    List<HostAttribute> attributes,
    this.docstring,
    bool isDataclass,
  ) : members = List.unmodifiable(members),
      attributes = List.unmodifiable(attributes) {
    _checkClassType<T>(_name, type);
    if (constructor case final build?
        when !identical(build.shape.result, type)) {
      HostModuleDeclaration.invalid(
        _name,
        'Constructor result differs from class descriptor',
      );
    }
    _checkClassMembers(_name, type, this.members, this.attributes);
    if (isDataclass) {
      _checkDataclass(_name, this.members, constructor?.shape.parameters);
    }
  }

  /// Matches nominal class identity across descriptor instances.
  static bool sameClassResult(
    HostType<Object?>? result,
    HostType<Object?>? type,
  ) =>
      result != null &&
      type != null &&
      result.kind == HostTypeKind.nominal &&
      result.qualifiedName == type.qualifiedName &&
      result.codecId == type.codecId &&
      result.codecVersion == type.codecVersion;

  /// The local class name.
  final String _name;

  /// The nominal descriptor.
  final HostType<T> type;

  /// The typed constructor.
  final HostConstructor<T>? constructor;

  /// The copied instance members.
  final List<HostMember<T>> members;

  /// The copied class attributes.
  final List<HostAttribute> attributes;

  /// The class documentation.
  final String? docstring;

  /// The signatures whose defaults checkout prepares before execution.
  Iterable<HostCallableShape> get shapes sync* {
    if (constructor case final build?) yield build.shape;
    for (final member in members) {
      if (member.shape case final shape?) yield shape;
    }
  }

  /// Builds an instance through checkout binding and result validation.
  T construct(List<MontyValue> args, Map<String, MontyValue> kwargs) =>
      (HostInvocation._dispatch(
                (constructor ?? (throw StateError('Missing constructor')))
                    ._function,
                args,
                kwargs,
              ) ??
              (throw StateError('Missing constructed value')))
          as T;

  /// Binds a method to a validated receiver view.
  ExternalFunction bind(T self, String memberName) {
    for (final member in members) {
      if (member.name == memberName && member.kind == HostMemberKind.method) {
        return (member._method ??
            (throw StateError('Missing instance method')))(self);
      }
    }
    HostModuleDeclaration.invalid(memberName, 'Expected instance method');
  }

  /// Adapts a method through checkout binding before entering its handler.
  Object? call(
    T self,
    HostMember<T> member,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) => HostInvocation._dispatch(
    (member._method ?? (throw StateError('Missing instance method')))(self),
    args,
    kwargs,
  );

  /// Adapts a class or static method through checkout binding.
  Object? callClass(
    ClassType<T> owner,
    HostMember<T> member,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) => HostInvocation._dispatch(
    (member._classMethod ?? (throw StateError('Missing class method')))(owner),
    args,
    kwargs,
  );

  /// Encodes a field after the wrapper conversion hook.
  Object? convert(
    String memberName,
    Object? value, {
    required Object? original,
  }) {
    for (final member in members) {
      if (member.name == memberName) {
        if (value is BoundMethod) {
          if (member.shape == null ||
              value.name != memberName ||
              !identical(value, original)) {
            HostModuleDeclaration.invalid(
              memberName,
              'Bound method differs from exposed read',
            );
          }
          return value;
        }
        final descriptor = _memberDescriptor(member);
        return _memberConversion.encode(descriptor, value, path: memberName);
      }
    }
    for (final attribute in attributes) {
      if (attribute.name == memberName) {
        return _memberConversion.encode(
          attribute.type,
          value,
          path: memberName,
        );
      }
    }
    return value;
  }

  /// Reads a declared field before the wrapper conversion hook.
  Object? read(T self, HostMember<T> member) =>
      (member._get ?? (throw StateError('Missing member getter')))(self);
}

void _checkClassType<T extends Object>(String name, HostType<T> type) {
  if (!isValidIdentifier(name) || type.kind != HostTypeKind.nominal) {
    HostModuleDeclaration.invalid(
      name,
      'Expected matching nominal class descriptor',
    );
  }
  final path =
      type.qualifiedName ?? (throw StateError('Missing qualified name'));
  if (path.substring(path.lastIndexOf('.') + 1) != name) {
    HostModuleDeclaration.invalid(
      name,
      'Expected matching nominal class descriptor',
    );
  }
  _checkType<T>(type, name);
}

void _checkClassMembers<T extends Object>(
  String name,
  HostType<T> type,
  List<HostMember<T>> members,
  List<HostAttribute> attributes,
) {
  final names = <String>{};
  for (final member in members) {
    if (!names.add(member.name)) {
      HostModuleDeclaration.duplicate('$name.${member.name}');
    }
    if (member._receiver != null && !identical(member._receiver, type)) {
      HostModuleDeclaration.invalid(
        '$name.${member.name}',
        'Incompatible receiver descriptor',
      );
    }
  }
  for (final attribute in attributes) {
    if (!isValidIdentifier(attribute.name)) {
      HostModuleDeclaration.invalid(name, 'Invalid class attribute');
    }
    if (!names.add(attribute.name)) {
      HostModuleDeclaration.duplicate('$name.${attribute.name}');
    }
  }
}

void _checkDataclass<T extends Object>(
  String name,
  List<HostMember<T>> members,
  List<HostParameter<Object?>>? parameters,
) {
  final fields = members
      .where((member) => member.kind == HostMemberKind.field)
      .toList();
  if (parameters == null ||
      parameters.length != fields.length ||
      fields.indexed.any(
        (entry) => !identical(
          entry.$2.parameter,
          parameters.elementAtOrNull(entry.$1),
        ),
      )) {
    HostModuleDeclaration.invalid(
      name,
      'Dataclass requires the ordered field constructor',
    );
  }
}

HostType<Object?> _memberDescriptor(HostMember<Object> member) =>
    member.valueType ??
    (member.shape ?? (throw StateError('Missing member shape'))).result;

void _checkFieldParameter<V>(HostParameter<V> parameter) {
  _checkParameter<V>(parameter);
  _validateParameters([parameter]);
}
