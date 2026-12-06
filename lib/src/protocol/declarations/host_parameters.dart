part of 'host_default.dart';

/// An immutable, validated sequence with a reified callback product.
final class HostParameters<A> {
  HostParameters._(List<HostParameter<Object?>> parameters, this._product)
    : _parameters = List.unmodifiable(parameters) {
    _validateParameters(_parameters);
  }

  final List<HostParameter<Object?>> _parameters;
  final A Function(List<Object?>) _product;

  /// Appends a parameter as the second field of a nested record.
  HostParameters<(A, B)> and<B>(HostParameter<B> parameter) {
    _checkParameter<B>(parameter);

    return _appendProduct<A, B>(this, parameter);
  }

  /// Appends a list of variadic positional values.
  HostParameters<(A, List<T>)> varArgs<T>(String name, HostType<T> type) {
    _checkType<T>(type, name);

    return _appendProduct<A, List<T>>(
      this,
      HostParameter<T>.varArgs(name, type),
    );
  }

  /// Appends a map of variadic keyword values.
  HostParameters<(A, Map<String, T>)> varKeywords<T>(
    String name,
    HostType<T> type,
  ) {
    _checkType<T>(type, name);

    return _appendProduct<A, Map<String, T>>(
      this,
      HostParameter<T>.varKeywords(name, type),
    );
  }

  /// Fixes the result representation before callback binding.
  HostSignature<A, R> returns<R>(HostType<R> type) {
    _checkType<R>(type, 'result');

    return HostSignature._(
      HostCallableShape(parameters: _parameters, result: type),
      _product,
    );
  }
}

HostParameters<(A, B)> _appendProduct<A, B>(
  HostParameters<A> product,
  HostParameter<Object?> parameter,
) => HostParameters._(
  [...product._parameters, parameter],
  (values) => (
    product._product(values),
    _requiredProductValue<B>(values, product._parameters.length),
  ),
);

T _requiredProductValue<T>(List<Object?> values, int index) {
  if (index < 0 || index >= values.length) {
    throw StateError('Missing variadic argument');
  }
  return values.elementAtOrNull(index) as T;
}
