import 'package:dart_monty/src/core/proto_session.dart'
    show parseTypeCheckFormat;

/// Selects the format for type-check diagnostics.
enum DiagnosticFormat {
  /// Includes source excerpts and context.
  full,

  /// Prints one line for each diagnostic.
  concise,

  /// Formats diagnostics for Azure Pipelines.
  azure,

  /// Formats diagnostics as a JSON array.
  json,

  /// Formats each diagnostic as one JSON line.
  jsonLines,

  /// Formats diagnostics as Reviewdog JSON.
  rdjson,

  /// Formats diagnostics as Pylint messages.
  pylint,

  /// Formats diagnostics for GitLab.
  gitlab,

  /// Formats diagnostics for GitHub Actions.
  github;

  /// Returns the wire name accepted by the worker.
  String get wireName => switch (this) {
    .full => 'full',
    .concise => 'concise',
    .azure => 'azure',
    .json => 'json',
    .jsonLines => 'jsonlines',
    .rdjson => 'rdjson',
    .pylint => 'pylint',
    .gitlab => 'gitlab',
    .github => 'github',
  };
}

/// The format that the configuration wire spelling [name] selects, or null
/// for null. An unknown spelling throws the same [ArgumentError] as a
/// session configuration does.
DiagnosticFormat? diagnosticFormatOf(String? name) {
  if (name == null) return null;
  final format = parseTypeCheckFormat(name);
  for (final candidate in DiagnosticFormat.values) {
    if (parseTypeCheckFormat(candidate.wireName) == format) return candidate;
  }

  throw StateError('no DiagnosticFormat selects $format');
}
