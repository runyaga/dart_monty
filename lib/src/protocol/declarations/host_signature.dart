part of 'host_default.dart';

/// A validated callback argument product and fixed return descriptor.
///
/// For generated host bindings. Hand-written host functions use
/// [ExternalFunction].
final class HostSignature<A, R> {
  const HostSignature._(this.shape, this._product);

  /// Handler-free metadata for declaration consumers.
  final HostCallableShape shape;
  final A Function(List<Object?>) _product;

  /// Copies ordered checker alternatives without changing the product.
  HostSignature<A, R> withOverloads(List<HostCallableShape> alternatives) =>
      HostSignature._(
        HostCallableShape(
          parameters: shape.parameters,
          result: shape.result,
          overloads: alternatives,
        ),
        _product,
      );

  /// Binds a synchronous implementation for checkout dispatch.
  ExternalFunction bindSync(
    String name,
    R Function(HostCall, A) handler, {
    String? docstring,
  }) {
    if (!isValidIdentifier(name)) {
      throw InvalidHostDeclaration._(name, 'Invalid Python callable name');
    }
    final function = ExternalFunction(
      name,
      (_, _) => throw _UndeclaredHostCallable(name),
      docstring: docstring,
    );
    HostExecutable._entries[function] = HostExecutable._(shape, (call, values) {
      return _synchronousHostResult(name, handler(call, _product(values)));
    });
    return function;
  }

  /// Binds an implementation with fixed Python coroutine identity.
  ExternalFunction bindAsync(
    String name,
    Future<R> Function(HostCall, A) handler, {
    String? docstring,
  }) {
    if (!isValidIdentifier(name)) {
      throw InvalidHostDeclaration._(name, 'Invalid Python callable name');
    }
    final function = ExternalFunction(
      name,
      (_, _) => throw _UndeclaredHostCallable(name),
      docstring: docstring,
    );
    HostExecutable._entries[function] = HostExecutable._(
      HostCallableShape(
        parameters: shape.parameters,
        result: shape.result,
        overloads: shape.overloads,
        isAsync: true,
      ),
      (call, values) => handler(call, _product(values)),
    );
    return function;
  }

  /// Binds a constructor with this argument product.
  HostConstructor<R> bindConstructor(
    R Function(HostCall, A) handler, {
    String? docstring,
  }) => HostConstructor._(bindSync('__call__', handler, docstring: docstring));

  /// Binds an instance method with an explicit receiver descriptor.
  HostMember<T> bindMethod<T extends Object>(
    String name,
    HostType<T> receiver,
    R Function(HostCall, T, A) handler, {
    String? docstring,
  }) {
    _checkType<T>(receiver, name);
    final prototype = bindSync(name, (_, _) => throw StateError('Receiver'));
    return HostMember._(
      name,
      HostMemberKind.method,
      receiver,
      HostExecutable.of(prototype).shape,
      null,
      null,
      docstring,
      null,
      (self) => bindSync(
        name,
        (call, args) => handler(call, self, args),
        docstring: docstring,
      ),
    );
  }

  /// Binds a class method with its registered class view.
  HostMember<T> bindClassMethod<T extends Object>(
    String name,
    HostType<T> receiver,
    R Function(HostCall, ClassType<T>, A) handler, {
    String? docstring,
  }) => _bindClassMember(
    name,
    receiver,
    HostMemberKind.classMethod,
    handler,
    docstring,
  );

  /// Binds a static method with an explicit owner descriptor.
  HostMember<T> bindStaticMethod<T extends Object>(
    String name,
    HostType<T> owner,
    R Function(HostCall, A) handler, {
    String? docstring,
  }) => _bindClassMember(
    name,
    owner,
    HostMemberKind.staticMethod,
    (call, _, args) => handler(call, args),
    docstring,
  );

  /// Starts an empty callback argument product.
  static HostParameters<()> empty() => HostParameters._(const [], (_) => ());

  /// Starts a product with the first parameter's direct value.
  static HostParameters<T> parameter<T>(HostParameter<T> parameter) {
    _checkParameter<T>(parameter);

    return HostParameters._([parameter], (values) => values.firstOrNull as T);
  }

  /// Starts a product with variadic positional values.
  static HostParameters<List<T>> varArgs<T>(String name, HostType<T> type) {
    _checkType<T>(type, name);

    return _start<List<T>>(HostParameter<T>.varArgs(name, type));
  }

  /// Starts a product with variadic keyword values.
  static HostParameters<Map<String, T>> varKeywords<T>(
    String name,
    HostType<T> type,
  ) {
    _checkType<T>(type, name);

    return _start<Map<String, T>>(HostParameter<T>.varKeywords(name, type));
  }
}

HostParameters<T> _start<T>(HostParameter<Object?> parameter) =>
    HostParameters._([
      parameter,
    ], (values) => _requiredProductValue<T>(values, 0));

extension<A, R> on HostSignature<A, R> {
  HostMember<T> _bindClassMember<T extends Object>(
    String name,
    HostType<T> owner,
    HostMemberKind kind,
    R Function(HostCall, ClassType<T>, A) handler,
    String? docstring,
  ) {
    _checkType<T>(owner, name);
    final prototype = bindSync(name, (_, _) => throw StateError('Receiver'));
    return HostMember._(
      name,
      kind,
      owner,
      HostExecutable.of(prototype).shape,
      null,
      null,
      docstring,
      null,
      null,
      classMethod: (view) => bindSync(
        name,
        (call, args) => handler(call, view, args),
        docstring: docstring,
      ),
    );
  }
}

R _synchronousHostResult<R>(String name, R result) {
  if (result is Future) {
    result.ignore();
    throw HostCallbackContractError._(
      name,
      null,
      'A synchronous host callback returned a Future',
    );
  }
  return result;
}
