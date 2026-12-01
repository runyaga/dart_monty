// Checks import, export and part URIs against declared package layers.
// Unclassified sources may reference unclassified files and external packages,
// but references to classified layers fail as unclassified. Generated proto
// files belong to protocol. Unclassified targets and external packages have
// no layer restriction.
// Run from the package root. An optional root argument supports fixture trees.
// Exit codes: 0 clean, 1 boundary violation, 2 parse error or missing lib/src.

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:path/path.dart' as p;

const _allowed = {
  'protocol': {'protocol'},
  'transport': {'transport', 'files', 'protocol'},
  'files': {'transport', 'files', 'protocol'},
  'core': {'core', 'transport', 'files', 'protocol'},
};

String? _layer(String path) {
  if (path.startsWith('lib/src/policy/') ||
      path.startsWith('lib/src/services/')) {
    return 'removed';
  }
  if (!path.startsWith('lib/src/') && path.startsWith('lib/')) return 'barrel';
  if (path.startsWith('lib/src/transport/files/')) return 'files';
  for (final layer in _allowed.keys) {
    if (path.startsWith('lib/src/$layer/')) return layer;
  }
  return null;
}

String? _rule(String? source, String? target, String uri) {
  if (source == 'removed' || target == 'removed') {
    return 'policy and services are outside core';
  }
  if (source == 'protocol' &&
      const {'dart:io', 'dart:ffi', 'dart:js_interop'}.contains(uri)) {
    return '$source forbids platform libraries';
  }
  if (uri.startsWith('file:')) return 'file URIs are not allowed';
  if (target == null) return null;
  if (source == null) return 'unclassified source references $target';
  if (!(_allowed[source]?.contains(target) ?? false)) {
    return '$source cannot reference $target';
  }
  return null;
}

void main(List<String> args) {
  final root = Directory(args.isEmpty ? '.' : args.single).absolute.uri;
  final directory = Directory.fromUri(root.resolve('lib/src/'));
  if (!directory.existsSync()) {
    stderr.writeln('missing directory: ${directory.path}');
    exitCode = 2;
    return;
  }
  final files =
      directory
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (files.isEmpty) {
    stderr.writeln('no Dart files under ${directory.path}');
    exitCode = 2;
    return;
  }
  for (final file in files) {
    final path = p.posix.relative(file.absolute.uri.path, from: root.path);
    final result = parseString(
      content: file.readAsStringSync(),
      path: file.path,
      throwIfDiagnostics: false,
    );
    if (result.errors.isNotEmpty) {
      for (final error in result.errors) {
        stderr.writeln(
          '$path:${result.lineInfo.getLocation(error.offset).lineNumber}: '
          'parse error: ${error.message}',
        );
      }
      exitCode = 2;
      continue;
    }
    for (final directive in result.unit.directives) {
      final uris = switch (directive) {
        NamespaceDirective() => [
          directive.uri,
          ...directive.configurations.map((configuration) => configuration.uri),
        ],
        PartDirective() => [directive.uri],
        _ => <StringLiteral>[],
      };
      for (final literal in uris) {
        final value = literal.stringValue;
        if (value == null) continue;
        final uri = Uri.parse(value);
        final target =
            uri.scheme == 'package' && uri.path.startsWith('dart_monty/')
            ? root.resolve('lib/${uri.path.substring('dart_monty/'.length)}')
            : !uri.hasScheme
            ? file.absolute.uri.resolveUri(uri)
            : null;
        final rule = _rule(
          _layer(path),
          target == null
              ? null
              : _layer(p.posix.relative(target.path, from: root.path)),
          value,
        );
        if (rule == null) continue;
        stderr.writeln(
          '$path:${result.lineInfo.getLocation(literal.offset).lineNumber}: '
          '$value: $rule',
        );
        if (exitCode != 2) exitCode = 1;
      }
    }
  }
}
