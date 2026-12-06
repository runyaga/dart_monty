/// Caches a value after its loader returns successfully.
final class SuccessfulValueCache<T> {
  /// Creates a cache that loads its value with the given loader.
  SuccessfulValueCache(this._loader);

  /// Loads the value once, then returns the cached value.
  T get value {
    if (!_resolved) {
      final loaded = _loader();
      _value = loaded;
      _resolved = true;
    }
    return _value;
  }

  final T Function() _loader;

  late T _value;
  bool _resolved = false;
}
