part of 'host_bindings.dart';

void _validateClasses(
  List<ClassType<Object>> classes,
  List<ClassInstance<Object>> receivers,
) {
  final views = <String, ClassType<Object>>{};
  for (final wrapper in [
    ...classes,
    for (final receiver in receivers) receiver.classType,
  ]) {
    if (wrapper.value.type == null) {
      HostModuleDeclaration.invalid(
        wrapper.value.name,
        'Expected declared class',
      );
    }
    final existing = views[wrapper.id];
    if (existing != null && !identical(existing, wrapper)) {
      HostModuleDeclaration.duplicate(wrapper.value.name);
    }
    views[wrapper.id] = wrapper;
  }
  final objects = <String, MontyValue>{...views};
  for (final receiver in receivers) {
    final existing = objects[receiver.id];
    if (existing != null && !identical(existing, receiver)) {
      HostModuleDeclaration.duplicate(receiver.classType.value.name);
    }
    objects[receiver.id] = receiver;
  }
}

extension on FrozenHostBindings {
  Object? _dispatchMember(
    ExternalFunction function,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) {
    final executable = HostExecutable.of(function);
    if (!_memberShapes.contains(executable.shape)) {
      HostModuleDeclaration.invalid(function.name, 'Unregistered class member');
    }
    final result = _pipeline(function.name, executable.shape)(
      executable,
      args,
      kwargs,
    );
    _validateConstructorResult(function, result);
    return result;
  }

  void _validateConstructorResult(ExternalFunction function, Object? result) {
    if (function.name != '__call__') return;
    final type = HostExecutable.of(function).shape.result;
    _conversion.encode(type, result, path: type.qualifiedName ?? function.name);
  }
}

bool _namedEager(ExposurePolicy policy, String name) =>
    policy != const ExposurePolicy.allPublic() && policy.exposes(name);

String _classStub(ClassType<Object> wrapper, {required String? name}) =>
    _ClassStub(wrapper, name ?? wrapper.value.name).render();

final class _ClassStub {
  _ClassStub(this.wrapper, this.name);
  final ClassType<Object> wrapper;
  final String name;
  final lines = <String>[];
  final classLines = <String>[];
  final callableViews = <String>[];

  String render() {
    _constructor();
    wrapper.value.members.forEach(_instanceMember);
    for (final member in wrapper.value.members) {
      _property(member);
      if (member.kind == HostMemberKind.classMethod ||
          member.kind == HostMemberKind.staticMethod) {
        _classMember(member);
      }
    }
    _attributes();
    final body = lines.isEmpty
        ? '    ...'
        : lines.map((line) => '    $line').join('\n');
    final helpers = callableViews.map((view) => '$view\n').join();
    if (classLines.isEmpty) return '${helpers}class $name:\n$body';
    final metaclass = '_${name}ClassView';
    final classBody = classLines.map((line) => '    $line').join('\n');
    return '${helpers}class $metaclass(type):\n$classBody\n'
        'class $name(metaclass=$metaclass):\n$body';
  }

  void _constructor() {
    if (wrapper.value.constructor case final constructor?
        when wrapper.allowsConstruction) {
      lines.add(
        _CallableStub(
          '__init__',
          constructor.shape,
          receiver: 'self',
          resultAnnotation: 'None',
        ).render(),
      );
    }
    if (!wrapper.allowsConstruction) {
      lines.add('def __init__(self, _unconstructible: Never) -> None: ...');
    }
  }

  void _instanceMember(HostMember<Object> member) {
    final policies = wrapper.instanceExposure;
    if (member.kind == HostMemberKind.field &&
        (policies.eagerAttrs.exposes(member.name) ||
            policies.lazyAttrs.exposes(member.name))) {
      lines.add('${member.name}: ${_memberType(member).annotation}');
    }
    if (member.kind == HostMemberKind.method &&
        policies.allowedMethods.exposes(member.name)) {
      lines.add(
        _CallableStub(
          member.name,
          _memberShape(member),
          receiver: 'self',
        ).render(),
      );
    }
  }

  void _property(HostMember<Object> member) {
    final policies = wrapper.instanceExposure;
    if (member.kind == HostMemberKind.property &&
        (_namedEager(policies.eagerAttrs, member.name) ||
            policies.lazyAttrs.exposes(member.name))) {
      lines
        ..add('@property')
        ..add(
          'def ${member.name}(self) -> ${_memberType(member).annotation}: ...',
        );
    }
  }

  void _classMember(HostMember<Object> member) {
    final classAllowed = wrapper.classExposure.allowedMethods.exposes(
      member.name,
    );
    if (classAllowed) classLines.add(_memberStub(member, member.name, 'cls'));
    if (!wrapper.instanceExposure.allowedMethods.exposes(member.name)) {
      return;
    }
    final isClass = member.kind == HostMemberKind.classMethod;
    if (classAllowed) {
      lines
        ..add(isClass ? '@classmethod' : '@staticmethod')
        ..add(_memberStub(member, member.name, isClass ? 'cls' : null));
    } else {
      final callable = '_${name}_${member.name}InstanceCallable';
      final callStub = _memberStub(member, '__call__', 'self');
      callableViews.add('class $callable:\n    $callStub');
      lines
        ..add('@property')
        ..add('def ${member.name}(self) -> $callable: ...');
    }
  }

  void _attributes() {
    final policies = wrapper.instanceExposure;
    for (final attribute in wrapper.value.attributes) {
      if (wrapper.classExposure.eagerAttrs.exposes(attribute.name) ||
          wrapper.classExposure.lazyAttrs.exposes(attribute.name)) {
        classLines.add('${attribute.name}: ${attribute.type.annotation}');
        if (_namedEager(policies.eagerAttrs, attribute.name) ||
            policies.lazyAttrs.exposes(attribute.name)) {
          lines.add('${attribute.name}: ${attribute.type.annotation}');
        }
      }
    }
  }

  String _memberStub(
    HostMember<Object> member,
    String stubName,
    String? receiver,
  ) => _CallableStub(
    stubName,
    _memberShape(member),
    receiver: receiver,
    resultAnnotation: _resultAnnotation(member),
  ).render();

  String? _resultAnnotation(HostMember<Object> member) {
    return member.kind == HostMemberKind.classMethod &&
            HostClassDeclaration.sameClassResult(
              member.shape?.result,
              wrapper.value.type,
            )
        ? name
        : null;
  }
}

HostCallableShape _memberShape(HostMember<Object> member) =>
    member.shape ?? (throw StateError('Missing member shape'));

HostType<Object?> _memberType(HostMember<Object> member) =>
    member.valueType ?? (throw StateError('Missing member type'));
