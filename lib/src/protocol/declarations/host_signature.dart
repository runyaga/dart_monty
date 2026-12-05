part of 'host_default.dart';

/// A validated callback argument product and fixed return descriptor.
final class HostSignature<A, R> {
  const HostSignature._(this.shape);

  /// Handler-free metadata for declaration consumers.
  final HostCallableShape shape;

  /// Copies ordered checker alternatives without changing the product.
  HostSignature<A, R> withOverloads(List<HostCallableShape> alternatives) =>
      HostSignature._(
        HostCallableShape(
          parameters: shape.parameters,
          result: shape.result,
          overloads: alternatives,
        ),
      );

  /// Starts an empty callback argument product.
  static HostParameters<()> empty() => HostParameters._(const []);

  /// Starts a product with the first parameter's direct value.
  static HostParameters<T> parameter<T>(HostParameter<T> parameter) {
    _checkParameter<T>(parameter);

    return HostParameters._([parameter]);
  }

  /// Starts a product with variadic positional values.
  static HostParameters<List<T>> varArgs<T>(String name, HostType<T> type) {
    _checkType<T>(type, name);

    return HostParameters._([HostParameter<T>.varArgs(name, type)]);
  }

  /// Starts a product with variadic keyword values.
  static HostParameters<Map<String, T>> varKeywords<T>(
    String name,
    HostType<T> type,
  ) {
    _checkType<T>(type, name);

    return HostParameters._([HostParameter<T>.varKeywords(name, type)]);
  }
}
