/// A supplied value or an explicit absence, independent of Python None.
sealed class HostOptional<T> {
  const HostOptional._();

  /// An omitted optional argument.
  const factory HostOptional.absent() = _Absent<T>;

  /// A supplied argument, including a nullable null.
  const factory HostOptional.present(T value) = _Present<T>;

  /// Whether a value is supplied.
  bool get isPresent;

  /// The supplied value, or a StateError for absence.
  T get value;
}

final class _Absent<T> extends HostOptional<T> {
  const _Absent() : super._();
  @override
  bool get isPresent => false;
  @override
  T get value => throw StateError('Optional argument is absent');
}

final class _Present<T> extends HostOptional<T> {
  const _Present(this.value) : super._();
  @override
  bool get isPresent => true;
  @override
  final T value;
}
