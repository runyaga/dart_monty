part of 'host_default.dart';

/// An immutable, validated sequence with a reified callback product.
final class HostParameters<A> {
  HostParameters._(List<HostParameter<Object?>> parameters)
    : _parameters = List.unmodifiable(parameters) {
    _validateParameters(_parameters);
  }

  final List<HostParameter<Object?>> _parameters;

  /// Appends a parameter as the second field of a nested record.
  HostParameters<(A, B)> and<B>(HostParameter<B> parameter) {
    _checkParameter<B>(parameter);

    return HostParameters._([..._parameters, parameter]);
  }

  /// Appends a list of variadic positional values.
  HostParameters<(A, List<T>)> varArgs<T>(String name, HostType<T> type) {
    _checkType<T>(type, name);

    return HostParameters._([
      ..._parameters,
      HostParameter<T>.varArgs(name, type),
    ]);
  }

  /// Appends a map of variadic keyword values.
  HostParameters<(A, Map<String, T>)> varKeywords<T>(
    String name,
    HostType<T> type,
  ) {
    _checkType<T>(type, name);

    return HostParameters._([
      ..._parameters,
      HostParameter<T>.varKeywords(name, type),
    ]);
  }

  /// Fixes the result representation before callback binding.
  HostSignature<A, R> returns<R>(HostType<R> type) {
    _checkType<R>(type, 'result');

    return HostSignature._(
      HostCallableShape(parameters: _parameters, result: type),
    );
  }
}
