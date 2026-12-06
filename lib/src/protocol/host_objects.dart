/// Host objects in the sandbox: each session's registry of the wrappers it
/// has sent (upstream's `InstanceStore`, pydantic-monty 1.1.0
/// `class_instance.py`, `monty-proto/src/python/class_instance.rs`).
///
/// The wrappers themselves, [ClassType] and [ClassInstance], and the
/// [HostClass] that describes a class, are values and live in the value
/// library (`src/protocol/values/host_class.dart`). This library re-exports
/// them for the session, the writer and the reader.
///
/// A wrapper is a policy: which attributes cross eagerly, which the sandbox
/// may read lazily, which methods it may call, and whether it may construct
/// the class. Dart has no reflection, so the members a policy names come
/// from a [HostClass], the Dart stand-in for the Python class object.
///
/// Both wrappers compare and hash by identity.
library;

import 'dart:async';

import 'package:dart_monty/src/protocol/arena_reader.dart'
    show HostObjectLookup;
import 'package:dart_monty/src/protocol/arena_writer.dart' show PythonRefusal;
import 'package:dart_monty/src/protocol/declarations/host_default.dart'
    show HostInvocation;
import 'package:dart_monty/src/protocol/monty_snapshot.dart'
    show ExternalException;
import 'package:dart_monty/src/protocol/python_exception.g.dart'
    show PythonException;
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:meta/meta.dart';

export 'package:dart_monty/src/protocol/values/monty_value.dart'
    show
        BoundMethod,
        ClassInstance,
        ClassInstanceInternal,
        ClassType,
        ClassTypeDeclarationInternal,
        ClassTypeInternal,
        ExposurePolicies,
        ExposurePolicy,
        HostClass;

/// One session's host objects by id: every [ClassInstance] and [ClassType]
/// that crossed into the sandbox, in one id namespace (upstream's
/// `InstanceStore`). Never part of a dump: a loaded session starts empty.
@internal
final class HostObjects {
  /// Enters checkout dispatch for declared members.
  HostObjects({
    this.invocationScope,
    String Function(Object)? callableReference,
    ExternalFunction? Function(String)? resolveCallable,
  }) : _callableReference = callableReference,
       _resolveCallable = resolveCallable;

  final String Function(Object)? _callableReference;
  final ExternalFunction? Function(String)? _resolveCallable;

  /// Validates a callable before encoding its dispatch name.
  String callableReference(Object reference, {bool writing = false}) {
    try {
      if (reference is BoundMethod) {
        _checkBoundReceiver(_conversionRegistry(this), reference);
        return _callableValidator(this)?.call(reference) ?? reference.name;
      }
      final validate = _callableValidator(this);
      if (validate != null) return validate(reference);
      return _unregisteredCallable(reference as ExternalFunction);
    } on Object catch (error) {
      if (writing) _callableValidationError(error, mark: true);
      rethrow;
    }
  }

  final Object? Function(MontyValue?, Object? Function())? invocationScope;

  final Map<String, MontyValue> _objects = {};

  /// The wrapper registered under [id], or null.
  MontyValue? operator [](String id) => _objects[id.toLowerCase()];

  /// Registers [wrapper] under its id. The same object re-sent with a new
  /// wrapper replaces the entry. An id bound to a different object is
  /// refused with `ValueError`.
  void register(MontyValue wrapper) {
    final id = BoundMethodInternal(wrapper).receiverId;
    _checkNoAlias(id, wrapper);
    _objects[id] = wrapper;
  }

  /// Registers the class [wrapper] only if its id is free, so a class an
  /// instance carries never replaces an explicitly sent one. An id bound to
  /// a different class is still refused.
  void registerIfAbsent(ClassType<Object> wrapper) {
    _checkNoAlias(wrapper.id, wrapper);
    _objects.putIfAbsent(wrapper.id, () => wrapper);
  }

  /// Forgets every object, as a load or a new checkout starts empty.
  void clear() => _objects.clear();

  /// The reader's view: a class or instance node resolves to the wrapper
  /// registered under its id.
  HostObjectLookup get lookup => (
    classType: _call,
    instance: _call,
    callable: (name) => _resolveCallable?.call(name),
  );

  /// The value a lazy attribute [name] of the object [id] resolves to.
  /// Null when it is not exposed (an underscore name, an unknown id, or an
  /// `AttributeError` from the wrapper). Any other throw propagates.
  Object? lookupLazyAttr(String id, String name) => switch (invocationScope) {
    final scope? => scope(this[id], () => _lookupLazyAttr(id, name)),
    null => _lookupLazyAttr(id, name),
  };

  /// Calls method [name] on the object [id]. An underscore name other than
  /// `__call__` is refused before any lookup. An unknown id raises
  /// `RuntimeError`.
  FutureOr<Object?> callMethod(
    String id,
    String name,
    List<MontyValue> args,
    Map<String, MontyValue> kwargs,
  ) => switch (invocationScope) {
    final scope? => scope(
      this[id],
      () => _callMethod(this[id], id, name, args, kwargs),
    ),
    null => _callMethod(this[id], id, name, args, kwargs),
  };
}

/// Throws `AttributeError` for a method name upstream never dispatches: one
/// starting with `_`, other than `__call__`.
@internal
void checkHostMethodName(String name) {
  if (name.startsWith('_') && name != '__call__') {
    throw ExternalException(
      PythonException.attributeError,
      "host method '$name' is not exposed",
    );
  }
}

Object _orNone(Object? value) => value ?? const MontyNone();

extension on HostObjects {
  Object? _lookupLazyAttr(String id, String name) {
    if (name.startsWith('_')) return null;
    try {
      return switch (this[id]) {
        final ClassInstance<Object> w => _orNone(w.lookupLazyAttr(name)),
        final ClassType<Object> w => _orNone(w.lookupLazyAttr(name)),
        _ => null,
      };
    } on ExternalException catch (e) {
      if (e.excType == .attributeError) return null;
      rethrow;
    }
  }

  /// The wrapper registered under [id], or null.
  MontyValue? _call(String id) => this[id];

  void _checkNoAlias(String id, MontyValue wrapper) {
    final existing = _objects[id];
    if (existing != null && !identical(existing.dartValue, wrapper.dartValue)) {
      throw PythonRefusal(
        wrapper,
        'its id is bound to a different object in this session',
        'ValueError',
        'wrapper id $id already identifies a different object in this '
            'session',
      );
    }
  }
}

HostObjects? get _conversionObjects =>
    Zone.current[_conversionKey] as HostObjects?;

HostObjects _conversionRegistry(HostObjects objects) =>
    objects._callableReference == null
    ? _conversionObjects ?? objects
    : objects;

String Function(Object)? _callableValidator(HostObjects objects) =>
    objects._callableReference ?? _conversionObjects?._callableReference;

String _unregisteredCallable(ExternalFunction function) {
  HostInvocation.checkRegistered(function, false);
  return function.name;
}

void _checkBoundReceiver(HostObjects objects, BoundMethod reference) {
  if (isDeclaredHostWrapper(reference.receiver) &&
      !identical(objects[reference.receiverId], reference.receiver)) {
    HostInvocation.unregistered(reference.name);
  }
}

Object? _callMethod(
  MontyValue? receiver,
  String id,
  String name,
  List<MontyValue> args,
  Map<String, MontyValue> kwargs,
) => switch (receiver) {
  final ClassInstance<Object> w => w.callMethod(name, args, kwargs),
  final ClassType<Object> w => w.callMethod(name, args, kwargs),
  _ => throw ExternalException(
    PythonException.runtimeError,
    "no host object registered for method call '$name' (id "
    '${id.toLowerCase()}) — the instance store is empty after loading '
    'a dump into a fresh session',
  ),
};

final _conversionKey = Object();
// Function-node validation failures retain their type through conversion.
final _callableValidationErrors = Expando<bool>();

/// Supplies checkout validation to temporary writers used by conversion.
T hostConversionScope<T>(HostObjects? objects, T Function() body) {
  if (objects?._callableReference == null && _conversionObjects == null) {
    return body();
  }

  return runZoned(body, zoneValues: {_conversionKey: objects});
}

/// Preserves function-node validation failures at conversion boundaries.
Object hostConversionError(Object error) {
  final failure = _callableValidationError(error);
  if (failure != null) throw failure;

  return error;
}

Exception? _callableValidationError(Object error, {bool mark = false}) {
  if (error is! Exception) return null;
  if (mark) _callableValidationErrors[error] = true;
  return _callableValidationErrors[error] == true ? error : null;
}
