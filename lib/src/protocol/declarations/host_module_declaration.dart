part of 'host_default.dart';

/// A typed non-callable module attribute.
final class HostAttribute {
  const HostAttribute._(this.name, this.type, this.dartValue);

  /// Validates and retains a named attribute.
  static HostAttribute value<T>(String name, HostType<T> type, T value) {
    HostModuleDeclaration.checkPath(name);
    if (type.representation != T) {
      HostModuleDeclaration.invalid(
        name,
        'Descriptor representation differs from $T',
      );
    }
    _validateHintAnnotation(type);
    _validateDefaultValue(type, value, name);
    return HostAttribute._(name, type, value);
  }

  /// The local Python name.
  final String name;

  /// The attribute descriptor.
  final HostType<Object?> type;

  /// The Dart attribute value.
  final Object? dartValue;
}

/// Internal immutable metadata for declared modules.
final class HostModuleDeclaration {
  /// Copies and validates declared membership without invoking handlers.
  HostModuleDeclaration(
    this.name,
    this.docstring,
    List<ExternalFunction> functions,
    List<HostAttribute> attributes,
    List<ExternalModule> modules,
    Map<String, String> reexports,
    List<String>? all,
  ) : functions = List.unmodifiable(functions),
      attributes = List.unmodifiable(attributes),
      modules = List.unmodifiable(modules),
      reexports = Map.unmodifiable(reexports),
      all = all == null ? null : List.unmodifiable(all) {
    checkPath(name);
    final names = <String>{};
    void reserve(String local) {
      if (!isValidIdentifier(local)) invalid(name, 'Invalid member: $local');
      if (!names.add(local)) throw _DuplicateHostDeclaration('$name.$local');
    }

    for (final function in functions) {
      HostExecutable.of(function);
      reserve(function.name);
    }
    for (final attribute in attributes) {
      reserve(attribute.name);
    }
    for (final module in modules) {
      final path = module.name;
      if (path == null ||
          !path.startsWith('$name.') ||
          path.substring(name.length + 1).contains('.')) {
        invalid(name, 'Expected a declared immediate child module');
      }
      reserve(path.substring(name.length + 1));
    }
    reexports.keys.forEach(reserve);
  }

  /// The qualified module path.
  final String name;

  /// The module documentation.
  final String? docstring;

  /// The callable members.
  final List<ExternalFunction> functions;

  /// The non-callable members.
  final List<HostAttribute> attributes;

  /// The immediate children.
  final List<ExternalModule> modules;

  /// The local alias targets.
  final Map<String, String> reexports;

  /// The ordered exports.
  final List<String>? all;

  /// Checks a qualified Python path.
  static void checkPath(String name) {
    if (!name.split('.').every(isValidIdentifier)) {
      invalid(name, 'Expected a qualified Python name');
    }
  }

  /// Rejects a duplicate namespace registration.
  static Never duplicate(String path) => throw _DuplicateHostDeclaration(path);

  /// Checks annotation names against the frozen stub namespace.
  static const void Function(HostType<Object?>, Set<String>) checkHints =
      _HostModuleDeclarationHints.checkHints;

  /// Rejects invalid checkout namespace data.
  static Never invalid(String path, String reason) =>
      throw InvalidHostDeclaration._(path, reason);
}

/// A namespace slot has multiple registrations.
final class DuplicateHostDeclaration implements Exception {
  /// Identifies the colliding symbol.
  const DuplicateHostDeclaration._(this.path);

  /// The colliding symbol.
  final String path;

  /// The affected parameter, when applicable.
  String? get parameterPath => null;

  /// The boundary violation.
  String get reason => 'Multiple registrations claim a namespace slot';

  /// Conflicting identities, when applicable.
  List<String> get identities => const [];

  /// Conflicting sources, when applicable.
  List<String> get sourceLocations => const [];

  /// The expected compatibility fingerprint, when applicable.
  String? get expected => null;

  /// The actual compatibility fingerprint, when applicable.
  String? get actual => null;
}

final class _DuplicateHostDeclaration extends DuplicateHostDeclaration {
  const _DuplicateHostDeclaration(super.path) : super._();

  @override
  String toString() => 'DuplicateHostDeclaration: $path: $reason';
}

extension _HostModuleDeclarationHints on HostModuleDeclaration {
  static void checkHints(HostType<Object?> type, Set<String> names) =>
      _validateBindingHint(type, names, type.annotation);
}
