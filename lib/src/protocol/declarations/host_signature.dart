part of 'host_default.dart';

/// A validated callback argument product and fixed return descriptor.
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
    HostExecutable._entries[function] = HostExecutable._(
      shape,
      (call, values) => handler(call, _product(values)),
    );
    return function;
  }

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
