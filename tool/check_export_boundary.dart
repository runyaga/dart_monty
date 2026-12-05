// Export-boundary check: what the public libraries expose, and what they must
// not.
//
// Run from the package root (not with `dart run`, which builds the native
// crate through hook/build.dart first; this check reads source only):
//   dart \
//     tool/check_export_boundary.dart [--update | --self-test]
// --update rewrites the golden list; --self-test runs the controls at the end
// of this file.
//
// A public library is any `.dart` file under lib/ outside lib/src/. For each
// one, resolved with the analyzer (element model, no bodies), this checks:
//
// 1. EXPORTS. No library under lib/src/worker/ (the worker stack: generated
//    protobuf, arena reader/writer, frames, channels) and nothing from
//    package:protobuf is reached through `export` directives, followed
//    transitively and regardless of `show`/`hide`, and no exported name is
//    declared in one.
// 2. SIGNATURES. No such declaration appears in a public signature: the
//    supertypes, type-parameter bounds and public members (fields, getters,
//    setters, methods, constructors) of every exported declaration, every
//    type a signature mentions, and, transitively, the public signatures of
//    every declaration of this package those types name, exported or not.
//    Private members are skipped; private classes are not, because their
//    public members are inherited by the public classes that extend them.
//    Every public type named by these signatures must also be exported by
//    the same public library, unless its library is a dart: SDK library.
//    Private supertypes are walked for inherited members.
// 3. GOLDEN. The exported names equal tool/export-golden.txt, per library,
//    and so do the public members of every declaration rule 2 reaches. A
//    difference prints the added and removed lines; review it as a public API
//    change, then rewrite the file with --update.
//
// THE MEMBER GOLDEN. Each declaration of this package that rule 2 reaches
// (exported, named by a public signature, or a supertype of one, private
// classes included) is printed once, in a `[members: <path>]` section for the
// library that declares it; the per-library `[<path>]` sections stay
// names-only, so a library that re-exports another does not repeat its
// members. A declaration prints its kind, modifiers, type parameters with
// bounds and supertypes; each public member prints its kind, modifiers,
// parameters (position, `required`, `covariant`, name, type and default
// value source) and type. Types are named with their library wherever the
// bare name could mean another declaration, and when two printed
// declarations share a name, an `[exports: <path>]` section records which
// one each public library exports. The printer is this tool's own and reads
// only the
// element model: the analyzer's display-string formatter is never called (the
// check fails if this file names it), so an analyzer upgrade changes the
// golden only where the element model changes.
//
// IMPORTS ARE ALLOWED. Rule 1 and 2 are "exported or in a public signature",
// not "reachable". A public library may import worker code and use it in
// function bodies and private members; the session built on the worker must
// do exactly that. A literal reachability rule would block it, so the walk
// over imports is reported for information and never fails the check.
//
// THE POST-CUTOVER RULE (the default. --post-cutover names it explicitly.)
// The public session's classes live under lib/src/worker/, so rules 1 and 2
// cannot hold once they are exported. Under the flag they become:
// 1'. A name declared under lib/src/worker/ may be exported only when it is
//    on the allowlist: the names sections of tool/export-golden.txt as
//    committed (read before --update rewrites it), so no second list can
//    drift from the golden. A run with --update still reports a name that
//    is not on that list, and exits 1, but writes the golden with it: that
//    is how a name enters the allowlist (the cutover regenerates the golden
//    this way), and the golden's diff is where a reviewer sees it.
// 2'. Nothing from the libraries that stay internal for good (the generated
//    protobuf and package:protobuf, the arena, the channels, the frame
//    scanner and the wire helpers: _neverPublic) is exported, reached by an
//    export directive or named in a public signature, allowlisted or not.
// The other worker declarations a public signature reaches are then walked
// and printed in the member golden like any other declaration. Rule 3 is
// unchanged.
//
// Exit codes: 0 pass, 1 a rule failed, 2 the check itself could not run.

import 'dart:collection';
import 'dart:convert' show jsonEncode;
import 'dart:io';

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/file_system/file_system.dart'
    show Folder, ResourceProvider;
import 'package:analyzer/file_system/overlay_file_system.dart'
    show OverlayResourceProvider;
import 'package:analyzer/file_system/physical_file_system.dart'
    show PhysicalResourceProvider;
// Not public API: see _analyzeUnder.
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart'
    show AnalysisContextCollectionImpl;
import 'package:path/path.dart' as p;

const _package = 'package:dart_monty/';
const _goldenPath = 'tool/export-golden.txt';

/// How to run this tool. Not `dart run`: that runs hook/build.dart first,
/// which builds the native crate, and this check reads source only.
const _command =
    'dart '
    'tool/check_export_boundary.dart';

/// URI prefixes no public library may export or name in a signature.
const _workerSources = [
  '${_package}src/protocol/arena_nodes.dart',
  '${_package}src/protocol/arena_reader.dart',
  '${_package}src/protocol/arena_writer.dart',
  '${_package}src/protocol/encoded_length.dart',
  '${_package}src/protocol/frame.dart',
  '${_package}src/protocol/frame_exception.dart',
  '${_package}src/protocol/frame_scan.dart',
  '${_package}src/protocol/host_objects.dart',
  '${_package}src/protocol/monty_error.dart',
  '${_package}src/protocol/monty_snapshot.dart',
  '${_package}src/protocol/proto/monty/v1/monty.pb.dart',
  '${_package}src/protocol/proto/monty/v1/monty.pbenum.dart',
  '${_package}src/protocol/python_keys.dart',
  '${_package}src/protocol/python_rules.dart',
  '${_package}src/protocol/raised_record.dart',
  '${_package}src/protocol/wire_scalars.dart',
  '${_package}src/transport/byte_tail.dart',
  '${_package}src/transport/channel_factory.dart',
  '${_package}src/transport/channel_factory_io.dart',
  '${_package}src/transport/channel_factory_stub.dart',
  '${_package}src/transport/channel_factory_web.dart',
  '${_package}src/transport/default_print.dart',
  '${_package}src/transport/default_print_io.dart',
  '${_package}src/transport/default_print_stub.dart',
  '${_package}src/transport/default_print_web.dart',
  '${_package}src/transport/monty_channel.dart',
  '${_package}src/transport/process_channel.dart',
  '${_package}src/transport/spawn_handle.dart',
  '${_package}src/transport/telemetry/invocation.dart',
  '${_package}src/transport/telemetry/monty_metric.dart',
  '${_package}src/transport/telemetry/monty_telemetry.dart',
  '${_package}src/transport/telemetry/telemetry.dart',
  '${_package}src/transport/telemetry/telemetry_attributes.dart',
  '${_package}src/transport/telemetry/telemetry_bridge.dart',
  '${_package}src/transport/telemetry/telemetry_channel.dart',
  '${_package}src/transport/telemetry/telemetry_events.dart',
  '${_package}src/transport/telemetry/telemetry_json.dart',
  '${_package}src/transport/telemetry/telemetry_metric_events.dart',
  '${_package}src/transport/telemetry/telemetry_metric_requests.dart',
  '${_package}src/transport/telemetry/telemetry_metrics.dart',
  '${_package}src/transport/telemetry/telemetry_recorder.dart',
  '${_package}src/transport/telemetry/telemetry_repr.dart',
  '${_package}src/transport/telemetry/telemetry_requests.dart',
  '${_package}src/transport/telemetry/telemetry_scalars.dart',
  '${_package}src/transport/telemetry/telemetry_turn_metrics.dart',
  '${_package}src/transport/telemetry/telemetry_values.dart',
  '${_package}src/transport/worker/asset_base.dart',
  '${_package}src/transport/worker/self_relaunch.dart',
  '${_package}src/transport/worker/self_relaunch_options.dart',
  '${_package}src/transport/worker/self_relaunch_status.dart',
  '${_package}src/transport/worker/self_relaunch_stub.dart',
  '${_package}src/transport/worker/worker_cache.dart',
  '${_package}src/transport/worker/worker_cache_error.dart',
  '${_package}src/transport/worker/worker_cache_source.dart',
  '${_package}src/transport/worker/worker_fingerprint.dart',
  '${_package}src/transport/worker/worker_install.dart',
  '${_package}src/transport/worker/worker_install_error.dart',
  '${_package}src/transport/worker/worker_install_fetcher.dart',
  '${_package}src/transport/worker/worker_install_request.dart',
  '${_package}src/transport/worker/worker_install_result.dart',
  '${_package}src/transport/worker/worker_locator.dart',
  '${_package}src/transport/worker/worker_manifest.dart',
  '${_package}src/transport/worker/worker_manifest_data.dart',
  '${_package}src/transport/worker/worker_verify_error.dart',
  '${_package}src/transport/worker/worker_verify_reason.dart',
  '${_package}src/transport/worker_channel.dart',
  '${_package}src/transport/worker_connection.dart',
  '${_package}src/transport/zone_database.dart',
  '${_package}src/transport/zone_database_io.dart',
  '${_package}src/transport/zone_database_stub.dart',
  '${_package}src/core/collect_streams.dart',
  '${_package}src/core/host_answers.dart',
  '${_package}src/core/monty.dart',
  '${_package}src/core/monty_session.dart',
  '${_package}src/core/os_policy.dart',
  '${_package}src/core/proto_session.dart',
  '${_package}src/core/resource_limits.dart',
  '${_package}src/core/tz_names.g.dart',
  '${_package}src/core/worker_pool.dart',
];

const List<String> _forbidden = [..._workerSources, 'package:protobuf/'];

/// The URI prefixes that stay internal for good: the generated protobuf,
/// the arena, the worker and process channels, the frame scanner and the
/// wire helpers (`lib/src/protocol/frame_exception.dart` is permitted as a public
/// export source).
const _neverPublic = [
  'package:protobuf/',
  '${_package}src/protocol/proto/',
  '${_package}src/protocol/arena_',
  '${_package}src/transport/channel_factory',
  '${_package}src/transport/monty_channel.dart',
  '${_package}src/transport/process_channel.dart',
  '${_package}src/transport/worker_channel.dart',
  '${_package}src/transport/worker_connection.dart',
  '${_package}src/protocol/frame.dart',
  '${_package}src/protocol/frame_scan.dart',
  '${_package}src/protocol/wire_scalars.dart',
  '${_package}src/protocol/encoded_length.dart',
];

/// What one run of the check found: the report.
final class _CheckExportBoundary {
  /// Exported names per public library, keyed by its path under lib/.
  final Map<String, List<String>> names = {};

  /// Printed declarations and members, per declaring library, keyed
  /// `members: <path under lib/>`.
  final Map<String, List<String>> members = {};

  /// Every own declaration rule 2 reached.
  final Set<Element> declarations = {};

  /// What each public library's exported names refer to.
  final Map<String, Map<String, Element>> exports = {};

  /// The names and member sections together, as the golden lists them.
  Map<String, List<String>> get sections => {...names, ...members};

  /// As [sections], with the `members:` sections' lines in one section: a
  /// conditional export selects a different file per platform, so platforms
  /// are compared on what they declare, not on which file declares it. The
  /// `exports:` sections keep their library.
  Map<String, List<String>> get platformSections => {
    ...names,
    for (final MapEntry(:key, :value) in members.entries)
      if (!key.startsWith('members: ')) key: value,
    'members': [
      for (final MapEntry(:key, :value) in members.entries)
        if (key.startsWith('members: ')) ...value,
    ],
  };

  /// Rule 1 and 2 failures.
  final List<String> violations = [];

  /// Forbidden libraries reached through imports only (allowed).
  final Set<String> importOnly = {};

  /// The conditional-directive branches analysed besides the default.
  final List<String> conditions = [];
}

/// Which rule set a run applies: the post-cutover rule with its [allowlist],
/// or the pre-cutover rule, which no run selects.
final class _Boundary {
  const _Boundary() : allowlist = null;

  const _Boundary.postCutover(Set<String> this.allowlist);

  /// The names a worker declaration may be exported under; null before the
  /// cutover, when none may.
  final Set<String>? allowlist;

  bool get postCutover => allowlist != null;

  /// Whether [uri] may not be exported or named in a public signature.
  bool forbids(Uri uri) {
    final text = uri.toString();

    return (postCutover ? _neverPublic : _forbidden).any(text.startsWith);
  }

  /// The forbidden file [element] is declared in, if any: its library, or a
  /// part file of it, since a part under lib/src/worker/ can declare members
  /// of a library that lives elsewhere.
  Uri? sourceOf(Element element) =>
      _sources(element).where(forbids).firstOrNull;

  /// Why exporting [element] as [name] breaks rule 1', or null.
  String? unlisted(Element element, String name) {
    final names = allowlist;
    if (names == null || names.contains(name)) return null;
    final worker = _sources(
      element,
    ).where((uri) => _workerSources.contains(uri.toString()));

    return worker.isEmpty
        ? null
        : 'exports $name, declared in ${worker.firstOrNull}, which is not on '
              'the allowlist (the names sections of $_goldenPath)';
  }
}

/// The allowlist the post-cutover rule reads from [golden]'s text: every
/// name in a public library's section.
Set<String> _allowlist(String golden) => {
  for (final MapEntry(:key, :value) in _parseGolden(golden).entries)
    if (!key.startsWith('members: ') && !key.startsWith('exports: ')) ...value,
};

final _setterSuffix = RegExp(r'=$');

List<Uri> _sources(Element element) => [
  ?element.library?.uri,
  for (final fragment in element.fragments)
    ?fragment.libraryFragment?.source.uri,
];

bool _isOwn(Uri uri) => uri.toString().startsWith(_package);

Future<void> main(List<String> args) async {
  final root = File.fromUri(Platform.script).parent.parent.path;
  try {
    exitCode = switch (args) {
      ['--self-test'] => await _selfTest(root),
      ['--self-test', '--shard', final shard] => await _selfTest(
        root,
        shard: shard,
      ),
      ['--self-test', final only] => await _selfTest(root, only: only),
      ['--update'] => await _run(root, update: true, post: true),
      [] => await _run(root, update: false, post: true),
      ['--post-cutover'] => await _run(root, update: false, post: true),
      ['--post-cutover', '--update'] => await _run(
        root,
        update: true,
        post: true,
      ),
      _ => _usage(),
    };
  } on Object catch (error, stack) {
    stderr
      ..writeln('ERROR: the export-boundary check could not run: $error')
      ..writeln(stack);
    exitCode = 2;
  }
}

int _usage() {
  stderr.writeln(
    'usage: $_command [--post-cutover] [--update] | '
    '--self-test [<name part> | --shard <i>/<n>]',
  );

  return 2;
}

Future<int> _run(
  String root, {
  required bool update,
  bool post = false,
}) async {
  final golden = File('$root/$_goldenPath');
  // The allowlist is the golden as committed, read before --update.
  final committed = golden.existsSync() ? golden.readAsStringSync() : '';
  final report = await _analyzeBoundary(
    root,
    PhysicalResourceProvider.INSTANCE,
    post ? _Boundary.postCutover(_allowlist(committed)) : const _Boundary(),
  );
  _checkToolSource(_toolSource(root), report);
  final sections = report.sections;
  final rendered = _renderGolden(sections);
  if (update) {
    golden.writeAsStringSync(rendered);
    stdout.writeln('wrote $_goldenPath');
  }
  final expected = update ? rendered : committed;
  final diff = _diffGolden(expected, sections);
  if (post) stdout.writeln('rule: post-cutover');
  _print(report, diff);
  final failed = report.violations.isNotEmpty || diff.isNotEmpty;
  stdout.writeln(failed ? 'EXPORT BOUNDARY RED' : 'EXPORT BOUNDARY GREEN');

  return failed ? 1 : 0;
}

void _print(_CheckExportBoundary report, List<String> diff) {
  final unique = report.names.values.expand((n) => n).toSet();
  for (final MapEntry(:key, :value) in report.names.entries) {
    stdout.writeln('$key: ${value.length} exported names');
  }
  final printed = [
    for (final MapEntry(:key, :value) in report.members.entries)
      if (key.startsWith('members: ')) ...value,
  ];
  final members = printed.where((line) => line.startsWith(' ')).length;
  stdout
    ..writeln('${unique.length} unique exported names')
    ..writeln(
      '${printed.length - members} declarations and $members public members '
      'from ${report.declarations.map((e) => e.library).toSet().length} '
      'declaring libraries',
    )
    ..writeln(
      'also analysed with: '
      '${report.conditions.isEmpty ? 'none' : report.conditions.join(', ')}',
    )
    ..writeln(
      'worker/protobuf libraries reached by import only (allowed): '
      '${report.importOnly.length}',
    );
  for (final violation in report.violations) {
    stdout.writeln('FAIL $violation');
  }
  if (diff.isNotEmpty) {
    stdout.writeln(
      'FAIL exported names or public members differ from $_goldenPath:',
    );
    diff.forEach(stdout.writeln);
    stdout.writeln(
      '  Review the diff as a public API change, then: '
      '$_command --update',
    );
  }
}

/// Resolves every public library under [root] through [provider], once with
/// no declared variables and once per combination of the conditions the
/// conditional `import`s and `export`s under lib/ test, so every branch, and
/// every branch reachable only through another, is selected.
Future<_CheckExportBoundary> _analyzeBoundary(
  String root,
  ResourceProvider provider,
  _Boundary boundary,
) async {
  final report = _CheckExportBoundary();
  await _analyzeUnder(root, provider, const {}, report, boundary);
  final defaults = report.platformSections;
  for (final declared in _platforms(_conditions(root, provider))) {
    final variant = _CheckExportBoundary();
    await _analyzeUnder(root, provider, declared, variant, boundary);
    final label = declared.entries
        .map((entry) => '${entry.key}==${entry.value}')
        .join(' ');
    report.conditions.add(label);
    report.violations.addAll([
      for (final violation in variant.violations) '[$label] $violation',
      for (final line in _diffNames(defaults, variant.platformSections))
        '[$label] $_differsFromDefault: $line',
    ]);
    report.importOnly.addAll(variant.importOnly);
  }

  return report;
}

const _differsFromDefault =
    'exported names or members differ from the default platform';

/// Above this many combinations the check refuses rather than slow down.
const _maxPlatforms = 64;

/// Every non-empty assignment of the [conditions]: each name absent or set
/// to one of the values tested for it.
List<Map<String, String>> _platforms(Map<String, Set<String>> conditions) {
  var platforms = [<String, String>{}];
  for (final MapEntry(:key, :value) in conditions.entries) {
    platforms = [
      for (final platform in platforms) ...[
        platform,
        for (final option in value.toList()..sort()) {...platform, key: option},
      ],
    ];
    if (platforms.length > _maxPlatforms) {
      throw StateError(
        'more than $_maxPlatforms combinations of directive conditions; '
        'narrow them or raise _maxPlatforms',
      );
    }
  }

  return platforms.where((platform) => platform.isNotEmpty).toList();
}

Future<void> _analyzeUnder(
  String root,
  ResourceProvider provider,
  Map<String, String> declared,
  _CheckExportBoundary report,
  _Boundary boundary,
) async {
  // The public AnalysisContextCollection has no declared-variables
  // parameter; the implementation class it constructs does.
  final collection = AnalysisContextCollectionImpl(
    includedPaths: [_libDir(root)],
    resourceProvider: provider,
    declaredVariables: declared,
  );
  try {
    for (final relative in _publicLibraries(root, provider)) {
      final session = collection
          .contextFor(_libPath(root, relative))
          .currentSession;
      final result = await session.getLibraryByUri('$_package$relative');
      if (result is! LibraryElementResult) {
        report.violations.add('$relative: did not resolve as a library');
        continue;
      }
      _checkLibrary(relative, result.element, report, boundary);
    }
    // Printed while the collection is alive: the elements belong to it.
    report.members
      ..addAll(_printDeclarations(report.declarations))
      ..addAll(_printAmbiguousExports(report.exports));
  } finally {
    await collection.dispose();
  }
}

/// Every `if (name == value)` a directive under lib/ tests: name to values.
Map<String, Set<String>> _conditions(String root, ResourceProvider provider) {
  final found = SplayTreeMap<String, Set<String>>();
  for (final path in _dartFiles(root, provider)) {
    final source = provider.getFile(_libPath(root, path)).readAsStringSync();
    final unit = parseString(content: source, throwIfDiagnostics: false).unit;
    for (final directive in unit.directives.whereType<NamespaceDirective>()) {
      for (final configuration in directive.configurations) {
        found
            .putIfAbsent(configuration.name.toSource(), () => {})
            .add(configuration.value?.stringValue ?? 'true');
      }
    }
  }

  return found;
}

List<String> _publicLibraries(String root, ResourceProvider provider) =>
    _dartFiles(
      root,
      provider,
    ).where((path) => !path.startsWith('src/')).toList();

/// The absolute, normalized lib/ directory under [root]: the analyzer
/// accepts no other form, and on Windows `'$root/lib'` mixes separators.
String _libDir(String root) => p.normalize(p.absolute(p.join(root, 'lib')));

/// The absolute path of [relative], a `/`-separated path under lib/.
String _libPath(String root, String relative) =>
    p.normalize(p.join(_libDir(root), relative));

/// Every `.dart` file under lib/, relative to it, as [provider] sees them
/// (so a self-test control's in-memory files are included).
List<String> _dartFiles(String root, ResourceProvider provider) {
  final lib = _libDir(root);
  final found = <String>[];
  final folders = [provider.getFolder(lib)];
  while (folders.isNotEmpty) {
    for (final child in folders.removeLast().getChildren()) {
      if (child is Folder) {
        folders.add(child);
      } else if (child.path.endsWith('.dart')) {
        found.add(p.posix.joinAll(p.split(p.relative(child.path, from: lib))));
      }
    }
  }

  return found..sort();
}

void _checkLibrary(
  String name,
  LibraryElement library,
  _CheckExportBoundary report,
  _Boundary boundary,
) {
  _checkExportDirectives(name, library, report, boundary);
  // A top-level variable exports a getter `x` and a setter `x=`: one name,
  // two elements, and both are walked.
  final exported = library.exportNamespace.definedNames2;
  report.exports[name] = Map.of(exported);
  report.names[name] = {
    for (final key in exported.keys) key.replaceFirst(_setterSuffix, ''),
  }.toList()..sort();
  final walker = _SignatureWalker(
    name,
    report.violations,
    boundary,
    exported.values.toSet(),
  );
  for (final MapEntry(:key, :value) in exported.entries) {
    if (boundary.sourceOf(value) case final uri?) {
      report.violations.add('$name: exports $key, declared in $uri');
    } else if (boundary.unlisted(
          value,
          key.replaceFirst(_setterSuffix, ''),
        )
        case final why?) {
      report.violations.add('$name: $why');
    }
    walker.add(value, key);
  }
  walker.run();
  report.declarations.addAll(
    walker.seen
        .map(_declarationOf)
        .nonNulls
        .where(
          (element) => boundary.sourceOf(element) == null,
        ),
  );
  report.importOnly.addAll(_forbiddenByImport(library, boundary));
}

/// Rule 1: export directives, followed transitively, ignoring combinators.
void _checkExportDirectives(
  String name,
  LibraryElement library,
  _CheckExportBoundary report,
  _Boundary boundary,
) {
  final seen = {library};
  final pending = [(library, name)];
  while (pending.isNotEmpty) {
    final (current, path) = pending.removeLast();
    for (final target in _exportedBy(current)) {
      final via = '$path > export ${target.uri}';
      if (boundary.forbids(target.uri)) {
        report.violations.add('$name: $via');
      } else if (_isOwn(target.uri) && seen.add(target)) {
        pending.add((target, via));
      }
    }
  }
}

Iterable<LibraryElement> _exportedBy(LibraryElement library) => [
  for (final fragment in library.fragments)
    for (final directive in fragment.libraryExports) ?directive.exportedLibrary,
];

/// The forbidden libraries reachable through imports and exports.
Set<String> _forbiddenByImport(LibraryElement library, _Boundary boundary) {
  final reached = <String>{};
  final seen = {library};
  final pending = [library];
  while (pending.isNotEmpty) {
    final current = pending.removeLast();
    final next = [
      ..._exportedBy(current),
      for (final fragment in current.fragments) ...fragment.importedLibraries,
    ];
    for (final target in next) {
      if (boundary.forbids(target.uri)) {
        reached.add(target.uri.toString());
      } else if (_isOwn(target.uri) && seen.add(target)) {
        pending.add(target);
      }
    }
  }

  return reached;
}

/// Rule 2: walks public signatures, iteratively, from the exported elements.
final class _SignatureWalker {
  _SignatureWalker(
    this._library,
    this._violations,
    this._boundary,
    this._exported,
  );

  final String _library;
  final List<String> _violations;
  final _Boundary _boundary;
  final Set<Element> _exported;
  final Set<Element> _unexported = {};
  final Set<Element> _seen = {};
  final List<(Element, String)> _pending = [];

  /// Every element walked so far.
  Set<Element> get seen => _seen;

  void add(Element element, String path) {
    if (_seen.add(element)) _pending.add((element, path));
  }

  void run() {
    while (_pending.isNotEmpty) {
      final (element, path) = _pending.removeLast();
      for (final (type, label) in _typesOf(element)) {
        _visitType(
          type,
          '$path ($label)',
          privateSupertype:
              element is InterfaceElement &&
              const {'extends', 'with', 'implements', 'on'}.contains(label),
        );
      }
      for (final member in _membersOf(element).where(
        (member) => member is! ConstructorElement || element.isPublic,
      )) {
        add(member, '$path.${member.displayName}');
      }
    }
  }

  void _visitType(
    DartType root,
    String path, {
    bool privateSupertype = false,
  }) {
    final types = [root];
    while (types.isNotEmpty) {
      final type = types.removeLast();
      final alias = type.alias;
      if (alias != null) {
        _reference(
          alias.element,
          path,
          privateSupertype: privateSupertype && identical(type, root),
        );
        types.addAll(alias.typeArguments);
      }
      types.addAll(_componentsOf(type));
      if (type is InterfaceType) {
        _reference(
          type.element,
          path,
          privateSupertype: privateSupertype && identical(type, root),
        );
      }
    }
  }

  void _checkExported(
    Element element,
    Uri uri,
    String path, {
    required bool privateSupertype,
  }) {
    if (privateSupertype && element.isPrivate) return;
    if (uri.scheme != 'dart' &&
        !_exported.contains(element) &&
        _unexported.add(element)) {
      _violations.add(
        '$_library: $path names ${element.displayName}, declared in $uri, '
        'which is not exported by $_library',
      );
    }
  }

  void _reference(
    Element element,
    String path, {
    bool privateSupertype = false,
  }) {
    final uri = element.library?.uri;
    if (uri == null) return;
    _checkExported(element, uri, path, privateSupertype: privateSupertype);
    if (_boundary.sourceOf(element) case final source?) {
      _violations.add(
        '$_library: $path names ${element.displayName}, declared in $source',
      );
    } else if (_isOwn(uri)) {
      add(element, '$path > ${element.displayName}');
    }
  }
}

/// The types a type is built from: arguments, parameters, fields, bounds.
List<DartType> _componentsOf(DartType type) => switch (type) {
  InterfaceType(:final typeArguments) => typeArguments,
  FunctionType(
    :final returnType,
    :final formalParameters,
    :final typeParameters,
  ) =>
    [
      returnType,
      for (final parameter in formalParameters) parameter.type,
      for (final parameter in typeParameters) ?parameter.bound,
    ],
  RecordType(:final positionalFields, :final namedFields) => [
    for (final field in positionalFields) field.type,
    for (final field in namedFields) field.type,
  ],
  _ => const [],
};

/// The types [element]'s own signature names, each with a label.
List<(DartType, String)> _typesOf(Element element) => [
  if (element is TypeParameterizedElement)
    for (final parameter in element.typeParameters)
      if (parameter.bound case final bound?)
        (bound, 'bound of ${parameter.displayName}'),
  ...switch (element) {
    InterfaceElement() => _supertypesOf(element),
    ExtensionElement(:final extendedType) => [(extendedType, 'on')],
    ExecutableElement(:final type) => [(type, 'signature')],
    VariableElement(:final type) => [(type, 'type')],
    TypeAliasElement(:final aliasedType) => [(aliasedType, 'aliased type')],
    _ => const <(DartType, String)>[],
  },
];

List<(DartType, String)> _supertypesOf(InterfaceElement element) => [
  if (element.supertype case final supertype?) (supertype, 'extends'),
  for (final type in element.mixins) (type, 'with'),
  for (final type in element.interfaces) (type, 'implements'),
  if (element is MixinElement)
    for (final type in element.superclassConstraints) (type, 'on'),
  if (element is ExtensionTypeElement)
    (element.representation.type, 'representation'),
];

/// The public members of [element], when it declares any.
List<Element> _membersOf(Element element) => switch (element) {
  InstanceElement() => [
    ...element.fields,
    ...element.getters,
    ...element.setters,
    ...element.methods,
    if (element is InterfaceElement) ...element.constructors,
  ].where((member) => member.isPublic).toList(),
  _ => const [],
};

// ---------------------------------------------------------------------------
// The member golden's printer. It reads the element model only; every type is
// printed by _type below, never by the analyzer's own formatter.
// ---------------------------------------------------------------------------

/// The library-level declaration [element] is or belongs to, when it is one
/// of this package's: a top-level variable for its implicit accessors.
Element? _declarationOf(Element element) {
  final declaration = switch (element) {
    PropertyAccessorElement(isOriginVariable: true, :final variable) =>
      variable,
    _ => element,
  };
  final library = declaration.library;
  if (library == null || !_isOwn(library.uri)) return null;

  return declaration.enclosingElement is LibraryElement ? declaration : null;
}

/// The member sections for [declarations]: per declaring library, each
/// declaration's line followed by its public members' lines, indented.
Map<String, List<String>> _printDeclarations(Set<Element> declarations) {
  _typeNames = _TypeNames(declarations);
  final byLibrary = SplayTreeMap<String, Map<String, Element>>();
  for (final element in declarations) {
    final path =
        (element.library ?? (throw StateError('Declaration has no library')))
            .uri
            .toString()
            .substring(_package.length);
    byLibrary.putIfAbsent('members: $path', () => {})[_sortKey(element)] =
        element;
  }

  return {
    for (final MapEntry(:key, :value) in byLibrary.entries)
      key: [
        for (final name in value.keys.toList()..sort())
          ..._printDeclaration(value[name]!),
      ],
  };
}

/// How [_type] names the declaration of a type or alias, set for each
/// printing run.
_TypeNames _typeNames = _TypeNames(const {});

/// A type's name with its library when the name alone could mean another
/// declaration: bare for what `dart:core` exports and for this package's
/// declarations whose name is unique (in the run, against `dart:core` and
/// against every type parameter the printed signatures declare),
/// `Name@<path under lib/>` for this package's others, and
/// `Name@<library URI>` for everything else.
final class _TypeNames {
  _TypeNames(Set<Element> declarations) {
    for (final element in declarations) {
      final name = _nameOf(element);
      _own[name] = (_own[name] ?? 0) + 1;
      [element, ..._membersOf(element)].forEach(_collectTypeParameters);
    }
  }

  final Map<String, int> _own = {};

  /// Every type parameter name in the printed signatures: a nominal type of
  /// the same name is qualified, so `T` is never both.
  final Set<String> _typeParameters = {};

  /// Whether more than one printed declaration is named [name].
  bool isAmbiguous(String name) => (_own[name] ?? 0) > 1;

  /// `Never`, bare unless a type parameter takes its name.
  String never() =>
      _typeParameters.contains('Never') ? 'Never@dart:core' : 'Never';

  String of(Element element) {
    final name = _nameOf(element);
    final library = element.library;
    if (library == null) return name;
    final core = library.typeProvider.objectElement.library;
    final fromCore = core.exportNamespace.get2(name);
    final shadowed = _typeParameters.contains(name);
    if (_isOwn(library.uri)) {
      final unique = (_own[name] ?? 0) <= 1 && fromCore == null && !shadowed;
      final path = library.uri.toString().substring(_package.length);

      return unique ? name : '$name@$path';
    }

    return fromCore == element && !shadowed ? name : '$name@${library.uri}';
  }

  void _collectTypeParameters(Element element) {
    if (element is TypeParameterizedElement) {
      _typeParameters.addAll(element.typeParameters.map(_nameOf));
    }
    final types = [for (final (type, _) in _typesOf(element)) type];
    while (types.isNotEmpty) {
      final type = types.removeLast();
      if (type is FunctionType) {
        _typeParameters.addAll(type.typeParameters.map(_nameOf));
      }
      types.addAll([...?type.alias?.typeArguments, ..._componentsOf(type)]);
    }
  }
}

/// For each public library, the declaring library of every exported name
/// that more than one printed declaration bears, in an `exports: <path>`
/// section: which of two `Item`s a library exports is API.
Map<String, List<String>> _printAmbiguousExports(
  Map<String, Map<String, Element>> exports,
) {
  final sections = <String, List<String>>{};
  for (final MapEntry(key: library, value: names) in exports.entries) {
    final lines = <String>{};
    for (final MapEntry(:key, :value) in names.entries) {
      final declaration = _declarationOf(value);
      if (declaration == null) continue;
      if (!_typeNames.isAmbiguous(_nameOf(declaration))) continue;
      final path =
          (declaration.library ??
                  (throw StateError('Declaration has no library')))
              .uri
              .toString()
              .substring(
                _package.length,
              );
      lines.add('${key.replaceFirst(_setterSuffix, '')}: $path');
    }
    if (lines.isNotEmpty) {
      sections['exports: $library'] = lines.toList()..sort();
    }
  }

  return sections;
}

String _sortKey(Element element) =>
    '${_nameOf(element)}${element is SetterElement ? '=' : ''}';

String _nameOf(Element element) => element.name ?? '<unnamed>';

List<String> _printDeclaration(Element element) {
  final name = _nameOf(element);
  final members = [
    for (final member in _membersOf(element))
      if (_printMember(member) case final line?) '  $name.$line',
    if (element is ClassElement && element.isSealed)
      for (final subtype in _permitted(element)) '  $name: permits $subtype',
  ]..sort();

  return [_printHead(element), ...members];
}

/// The declaration lines of [element]'s supertypes in this package, other
/// than [sealed], transitively: a subtype can reach a public type through a
/// private ancestor.
Iterable<String> _ancestors(InterfaceElement element, ClassElement sealed) {
  final seen = {element, sealed};
  final pending = [element];
  final heads = <String>[];
  while (pending.isNotEmpty) {
    final current = pending.removeLast();
    for (final type in [
      ?current.supertype,
      ...current.mixins,
      ...current.interfaces,
      if (current is MixinElement) ...current.superclassConstraints,
    ]) {
      final ancestor = type.element;
      if (_isOwn(ancestor.library.uri) && seen.add(ancestor)) {
        heads.add(_printHead(ancestor));
        pending.add(ancestor);
      }
    }
  }

  return heads;
}

/// The declaration line of every subtype of the sealed class [sealed],
/// private ones included, and of each sealed subtype's in turn: exhaustive
/// switches over [sealed] depend on which subtypes exist and on what each
/// one extends and implements, so all of it is API.
List<String> _permitted(ClassElement sealed) {
  final found = <String>{};
  final pending = [sealed];
  while (pending.isNotEmpty) {
    final parent = pending.removeLast();
    final library = parent.library;
    final candidates = <InterfaceElement>[
      ...library.classes,
      ...library.mixins,
      ...library.enums,
    ];
    for (final candidate in candidates) {
      final supertypes = [
        ?candidate.supertype,
        ...candidate.mixins,
        ...candidate.interfaces,
        if (candidate is MixinElement) ...candidate.superclassConstraints,
      ];
      if (!supertypes.any((type) => type.element == parent)) continue;
      if (found.add(_printHead(candidate)) &&
          candidate is ClassElement &&
          candidate.isSealed) {
        pending.add(candidate);
      }
      found.addAll(_ancestors(candidate, sealed).map((head) => 'via $head'));
    }
  }

  // An ancestor that is itself a permitted subtype is listed once, as one.
  found.removeWhere(
    (line) => line.startsWith('via ') && found.contains(line.substring(4)),
  );

  return found.isEmpty ? const ['nothing'] : (found.toList()..sort());
}

/// The declaration's own line: modifiers, kind, name, type parameters,
/// supertypes or type.
String _printHead(Element element) {
  final name = _nameOf(element);
  final generics = element is TypeParameterizedElement
      ? _typeParameters(element.typeParameters)
      : '';

  return switch (element) {
    ClassElement() => _words([
      ..._classModifiers(element),
      'class $name$generics${_supertypes(element)}',
    ]),
    MixinElement() => _words([
      if (element.isBase) 'base',
      'mixin $name$generics${_constraints(element)}',
    ]),
    EnumElement() => 'enum $name$generics${_supertypes(element)}',
    ExtensionTypeElement(:final representation) =>
      'extension type $name$generics'
          '(${_type(representation.type)} ${_nameOf(representation)})'
          '${_list(' implements ', element.interfaces, keepObject: true)}',
    ExtensionElement(:final extendedType) =>
      'extension $name$generics on ${_type(extendedType)}',
    TypeAliasElement(:final aliasedType) =>
      'typedef $name$generics = ${_type(aliasedType)}',
    TopLevelVariableElement() => _words([
      if (element.isExternal) 'external',
      ..._variableModifiers(element),
      'variable',
      _type(element.type),
      ?_constantValue(element),
    ], prefix: '$name: '),
    ExecutableElement() => _printExecutable(element, name),
    _ => throw StateError(
      'no canonical form for ${element.kind.displayName} $name',
    ),
  };
}

/// ` on C implements I`.
String _constraints(MixinElement element) =>
    _list(' on ', element.superclassConstraints) +
    _list(' implements ', element.interfaces);

List<String> _classModifiers(ClassElement element) => element.isSealed
    ? ['sealed']
    : [
        if (element.isAbstract) 'abstract',
        if (element.isBase) 'base',
        if (element.isInterface) 'interface',
        if (element.isFinal) 'final',
        if (element.isMixinClass) 'mixin',
      ];

/// ` extends S with M implements I`, leaving out the implicit `Object` and
/// an enum's implicit `Enum`.
String _supertypes(InterfaceElement element) {
  final supertype = element.supertype;
  final implicit =
      supertype == null ||
      supertype.isDartCoreObject ||
      (element is EnumElement && supertype.isDartCoreEnum);

  return '${implicit ? '' : ' extends ${_type(supertype)}'}'
      '${_list(' with ', element.mixins)}'
      '${_list(' implements ', element.interfaces)}';
}

/// [types] after [keyword], leaving out a redundant `Object`, unless
/// [keepObject]: an extension type is an `Object` only if it says so.
String _list(
  String keyword,
  List<DartType> types, {
  bool keepObject = false,
}) {
  final shown = [
    for (final type in types)
      if (keepObject || !type.isDartCoreObject) type,
  ];

  return shown.isEmpty ? '' : '$keyword${shown.map(_type).join(', ')}';
}

/// One member's line, after `Declaration.`, or null when it only stands for
/// another one (a field's implicit accessors, an explicit getter's field) or
/// cannot be called from outside (an enum's constructors).
String? _printMember(Element member) {
  final name = _nameOf(member);

  return switch (member) {
    ConstructorElement(enclosingElement: EnumElement()) ||
    FieldElement(isOriginGetterSetter: true) ||
    PropertyAccessorElement(isOriginVariable: true) => null,
    ConstructorElement() => _words([
      if (member.isExternal) 'external',
      if (member.isConst) 'const',
      if (member.isFactory) 'factory',
      'constructor${_parameters(member.formalParameters)}',
      if (member.redirectedConstructor != null) 'redirecting',
    ], prefix: '$name: '),
    FieldElement() => _words([
      if (member.isStatic) 'static',
      if (member.isAbstract) 'abstract',
      if (member.isExternal) 'external',
      if (member.isCovariant) 'covariant',
      ..._variableModifiers(member),
      if (member.isEnumConstant)
        'enum value #${_enumIndex(member)}'
      else
        'field',
      _type(member.type),
      ?_constantValue(member),
    ], prefix: '$name: '),
    ExecutableElement() => _printExecutable(member, name),
    _ => throw StateError(
      'no canonical form for member ${member.kind.displayName} $name',
    ),
  };
}

/// `late`, `const` or `final`, and `settable` when the variable has a
/// public setter: a `late final` one without an initializer has one, and
/// gaining an initializer removes it.
List<String> _variableModifiers(PropertyInducingElement element) => [
  if (element.isLate) 'late',
  if (element.isConst) 'const' else if (element.isFinal) 'final',
  if (element.setter case final setter? when setter.isPublic) 'settable',
];

/// A method, operator, getter, setter or top-level function.
String _printExecutable(ExecutableElement element, String name) {
  final kind = switch (element) {
    GetterElement() => 'getter',
    SetterElement() => 'setter',
    MethodElement(isOperator: true) => 'operator',
    MethodElement() => 'method',
    TopLevelFunctionElement() => 'function',
    _ => throw StateError('no canonical form for $name'),
  };
  final signature = switch (element) {
    GetterElement() => ' -> ${_type(element.returnType)}',
    SetterElement() => _parameters(element.formalParameters),
    _ =>
      '${_typeParameters(element.typeParameters)}'
          '${_parameters(element.formalParameters)}'
          ' -> ${_type(element.returnType)}',
  };
  final member = element.enclosingElement is! LibraryElement;

  return _words([
    if (element.isStatic && member) 'static',
    if (element.isAbstract) 'abstract',
    if (element.isExternal) 'external',
    '$kind$signature',
  ], prefix: '${element is SetterElement ? '$name=' : name}: ');
}

String _words(List<String> words, {String prefix = ''}) =>
    '$prefix${words.join(' ')}';

String _typeParameters(List<TypeParameterElement> parameters) =>
    parameters.isEmpty
    ? ''
    : '<${parameters.map((parameter) {
        final bound = parameter.bound;

        return '${_nameOf(parameter)}'
            '${bound == null ? '' : ' extends ${_type(bound)}'}';
      }).join(', ')}>';

/// `(A a, [B b = 1], {required C c, D d})`; with [positionalNames] false,
/// as in a function type, positional parameters print their types only.
String _parameters(
  List<FormalParameterElement> parameters, {
  bool positionalNames = true,
}) {
  String one(FormalParameterElement parameter) {
    final name = parameter.isNamed || positionalNames
        ? ' ${_nameOf(parameter)}'
        : '';
    final source = _oneLine(parameter.defaultValueCode);
    final resolved = source != null && _reference.hasMatch(source)
        ? _constant(parameter.computeConstantValue())
        : null;
    final value = resolved == null || resolved == source
        ? source
        : '$source ($resolved)';

    return _words([
      if (parameter.isCovariant) 'covariant',
      if (parameter.isRequiredNamed) 'required',
      '${_type(parameter.type)}$name${value == null ? '' : ' = $value'}',
    ]);
  }

  final required = [
    for (final parameter in parameters)
      if (parameter.isRequiredPositional) one(parameter),
  ];
  final optional = [
    for (final parameter in parameters)
      if (parameter.isOptionalPositional) one(parameter),
  ];
  final keyed = [
    for (final parameter in parameters)
      if (parameter.isNamed) one(parameter),
  ];

  return '(${[
    ...required,
    if (optional.isNotEmpty) '[${optional.join(', ')}]',
    if (keyed.isNotEmpty) '{${keyed.join(', ')}}',
  ].join(', ')})';
}

/// A default value that only names a constant: the printer adds the value,
/// since changing the constant changes the default.
final _reference = RegExp(r'^[A-Za-z_$][\w$]*(\.[A-Za-z_$][\w$]*)*$');

/// The position of the enum value [field] among its enum's values: `index`
/// and the order of `values` are API.
int _enumIndex(FieldElement field) =>
    (field.enclosingElement as EnumElement).constants.indexOf(field);

/// `= value` for a `const` variable whose value [_constant] can print.
String? _constantValue(PropertyInducingElement element) {
  if (!element.isConst || element is FieldElement && element.isEnumConstant) {
    return null;
  }
  final value = _constant(element.computeConstantValue());

  return value == null ? null : '= $value';
}

/// A constant's value when it is null, a bool, a number, a string or an
/// enum value; null for anything else, which the golden then leaves out.
String? _constant(DartObject? value) {
  if (value == null) return null;
  if (value.isNull) return 'null';
  final simple =
      value.toBoolValue() ?? value.toIntValue() ?? value.toDoubleValue();
  if (simple != null) return '$simple';
  if (value.toStringValue() case final text?) {
    return _oneLine(jsonEncode(text));
  }
  if (value.variable case final FieldElement field when field.isEnumConstant) {
    return '${_nameOf(field.enclosingElement)}.${_nameOf(field)}';
  }

  return null;
}

/// [source] on one line, as the golden is line-based: line endings
/// normalized to `\n` (a CRLF checkout prints the same), then backslash and
/// newline escaped, reversibly.
String? _oneLine(String? source) => source
    ?.replaceAll('\r\n', '\n')
    .replaceAll('\r', '\n')
    .replaceAll(r'\', r'\\')
    .replaceAll('\n', r'\n');

/// The tool's canonical text for [type]: the alias when the type was written
/// through one, type arguments, and `?` for a nullable type.
String _type(DartType type) {
  final nullable = type.nullabilitySuffix == NullabilitySuffix.question;
  if (type.alias case InstantiatedTypeAliasElement(
    :final element,
    :final typeArguments,
  )) {
    final aliasNullable =
        element.aliasedType.nullabilitySuffix == NullabilitySuffix.question;

    return '${_typeNames.of(element)}${_arguments(typeArguments)}'
        '${nullable && !aliasNullable ? '?' : ''}';
  }
  final suffix = nullable ? '?' : '';

  return switch (type) {
    DynamicType() => 'dynamic',
    VoidType() => 'void',
    InvalidType() => throw StateError('an unresolved type in a signature'),
    NeverType() => '${_typeNames.never()}$suffix',
    InterfaceType(:final element, :final typeArguments) =>
      '${_typeNames.of(element)}${_arguments(typeArguments)}$suffix',
    TypeParameterType(:final element) => '${_nameOf(element)}$suffix',
    FunctionType(
      :final returnType,
      :final typeParameters,
      :final formalParameters,
    ) =>
      '${_type(returnType)} Function${_typeParameters(typeParameters)}'
          '${_parameters(formalParameters, positionalNames: false)}$suffix',
    RecordType() => '${_record(type)}$suffix',
    _ => throw StateError('no canonical form for a ${type.runtimeType}'),
  };
}

/// `(A, {B b})`, and `(A,)` for one positional field alone.
String _record(RecordType type) {
  final positional = type.positionalFields.map((field) => _type(field.type));
  final named = [
    for (final field in type.namedFields) '${_type(field.type)} ${field.name}',
  ];
  final fields = [
    ...positional,
    if (named.isNotEmpty) '{${named.join(', ')}}',
  ];

  final trailing = fields.length == 1 && named.isEmpty ? ',' : '';

  return '(${fields.join(', ')}$trailing)';
}

String _arguments(List<DartType> arguments) =>
    arguments.isEmpty ? '' : '<${arguments.map(_type).join(', ')}>';

/// Identifiers in a Dart [source] that reach the analyzer's display-string
/// formatter, with their line numbers. The printer above must not use it.
List<String> _formatterReferences(String source) {
  final result = parseString(content: source, throwIfDiagnostics: false);
  final found = <String>[];
  result.unit.accept(
    _IdentifierVisitor((node) {
      if (_formatter.hasMatch(node.name)) {
        final line = result.lineInfo.getLocation(node.offset).lineNumber;
        found.add('${node.name} at line $line');
      }
    }),
  );

  return found;
}

final _formatter = RegExp('displaystring', caseSensitive: false);

final class _IdentifierVisitor extends RecursiveAstVisitor<void> {
  const _IdentifierVisitor(this._onIdentifier);

  final void Function(SimpleIdentifier node) _onIdentifier;

  @override
  void visitSimpleIdentifier(SimpleIdentifier node) {
    _onIdentifier(node);
    super.visitSimpleIdentifier(node);
  }
}

String _toolSource(String root) =>
    File('$root/tool/check_export_boundary.dart').readAsStringSync();

void _checkToolSource(String source, _CheckExportBoundary report) {
  for (final reference in _formatterReferences(source)) {
    report.violations.add(
      'tool/check_export_boundary.dart: names the analyzer formatter, '
      '$reference; print types with _type',
    );
  }
}

/// The golden file's text for [names].
String _renderGolden(Map<String, List<String>> names) {
  final out = StringBuffer()
    ..writeln('# Every name each public library exports, one section per')
    ..writeln('# library, then every declaration those names reach, with its')
    ..writeln('# public members, once, in a "members:" section for the library')
    ..writeln('# that declares it (and, for a name two of them share, an')
    ..writeln('# "exports:" section saying which one each library exports).')
    ..writeln('# tool/check_export_boundary.dart fails on')
    ..writeln('# any difference. A diff here is a public API change: review')
    ..writeln('# it as one, then regenerate this file with')
    ..writeln('#   $_command --update');
  for (final MapEntry(:key, :value) in names.entries) {
    out
      ..writeln()
      ..writeln('[$key]');
    value.forEach(out.writeln);
  }

  return out.toString();
}

/// The added (`+`) and removed (`-`) names, per library.
List<String> _diffGolden(String golden, Map<String, List<String>> names) =>
    _diffNames(_parseGolden(golden), names);

List<String> _diffNames(
  Map<String, Iterable<String>> expected,
  Map<String, List<String>> names,
) {
  final libraries = {...expected.keys, ...names.keys}.toList()..sort();
  final diff = <String>[];
  for (final library in libraries) {
    // Member lines are indented in the file; the indent is layout only.
    final want = {
      for (final line in expected[library] ?? const <String>[]) line.trim(),
    };
    final have = {
      for (final line in names[library] ?? const <String>[]) line.trim(),
    };
    final lines = [
      for (final name in have.difference(want)) '  + $name',
      for (final name in want.difference(have)) '  - $name',
    ]..sort((a, b) => a.substring(4).compareTo(b.substring(4)));
    if (lines.isNotEmpty) diff.addAll(['  [$library]', ...lines]);
  }

  return diff;
}

Map<String, Set<String>> _parseGolden(String text) {
  final sections = <String, Set<String>>{};
  var current = <String>{};
  for (final raw in text.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#')) continue;
    if (line.startsWith('[') && line.endsWith(']')) {
      current = sections[line.substring(1, line.length - 1)] = <String>{};
    } else {
      current.add(line);
    }
  }

  return sections;
}

// ---------------------------------------------------------------------------
// Negative and positive controls. Each one edits the package IN MEMORY (an
// analyzer overlay; nothing on disk changes) and asserts the check's verdict.
// An edit whose anchor is missing throws, so a control can never pass by
// silently not applying.
// ---------------------------------------------------------------------------

String Function(String) _insertBefore(String anchor, String text) =>
    (original) => _replaceOnce(original, anchor, '$text$anchor');

String Function(String) _insertAfter(String anchor, String text) =>
    (original) => _replaceOnce(original, anchor, '$anchor$text');

String _replaceOnce(String original, String anchor, String replacement) {
  final first = original.indexOf(anchor);
  if (first < 0 || original.indexOf(anchor, first + 1) >= 0) {
    throw StateError('control anchor not found exactly once: "$anchor"');
  }

  return original.replaceFirst(anchor, replacement);
}

/// Which rules a control must trip: none, only the golden list, only the
/// boundary rules (the golden list unchanged), or both.
enum _Verdict { pass, golden, boundary, both }

final class _Control {
  const _Control(
    this.name,
    this.verdict,
    this.mentions,
    this.edits, {
    this.needsImport = false,
    this.alsoMentions = const [],
    this.base,
    this.section,
    this.toolEdit,
    this.postCutover = false,
  });

  final String name;
  final _Verdict verdict;

  /// Text the failure output must contain.
  final String mentions;

  /// Whether a worker library must be reached through an import.
  final bool needsImport;

  /// Package-relative path to edit (a missing file starts empty).
  final Map<String, String Function(String original)> edits;

  /// More text the failure output must contain.
  final List<String> alsoMentions;

  /// Edits the golden is generated from, in place of the committed golden,
  /// so a control can change one detail of a declaration the package lacks.
  final Map<String, String Function(String original)>? base;

  /// A member section the edited package must print exactly.
  final (String, String)? section;

  /// An edit to this tool's own source before its formatter scan.
  final String Function(String original)? toolEdit;

  /// Whether the control runs under --post-cutover, its allowlist read from
  /// the golden it is compared with.
  final bool postCutover;
}

const _proto =
    "import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart'"
    ' as boundary_probe;\n';
const _nestedProbe =
    "import 'package:dart_monty/src/boundary_probe_a.dart'"
    ' as boundary_probe;\n';
const _valueAnchor = 'sealed class MontyValue {\n';
const _partAnchor = "part 'monty_value_scalars.dart';";

const _memoryFile = 'lib/src/core/mount/memory_file.dart';
const _memoryAnchor = 'final class MemoryFile implements AbstractFile {\n';
const _listSignature =
    'static List<MemoryFile> listFromJson(List<Object?> jsonList)';
const String _mountFile = _memoryFile;

/// A static method whose parameter's type a control changes, added to
/// MemoryFile.
String Function(String) _listProbe(String signature) =>
    _insertAfter(_memoryAnchor, '  $signature => const [];\n');

/// A public method with a bounded type parameter, added to MemoryFile.
String Function(String) _boundProbe(String bound) => _insertAfter(
  _memoryAnchor,
  '  T boundaryProbe<T extends $bound>(T value) => value;\n',
);

/// MemoryFile extending a private class, whose public members are
/// inherited: [members] is that class's body.
String Function(String) _privateBase(String members) =>
    (s) => _replaceOnce(
      s,
      _memoryAnchor,
      'abstract class _BoundaryProbeBase {\n'
      '  const _BoundaryProbeBase();\n'
      '$members}\n'
      'final class MemoryFile extends _BoundaryProbeBase '
      'implements AbstractFile {\n',
    );

const _shapeFile = 'lib/boundary_probe_shapes.dart';
const _shapeSource =
    'sealed class BoundaryNode {}\n'
    'abstract interface class BoundaryFile implements BoundaryNode {}\n'
    'enum BoundaryMode { readOnly, readWrite }\n'
    'const defaultLimit = 100;\n'
    'class BoundaryMount { '
    'const BoundaryMount({int limit = defaultLimit}); }\n';

String _hiddenNode(String implements) =>
    '\nfinal class _BoundaryProbeNode extends BoundaryNode$implements {}\n';

/// Exports `Item` from [usual], or from [other] when the condition holds.
String _swapExport(String usual, String other) =>
    "export 'src/boundary_probe_$usual.dart'\n"
    "    if (dart.library.boundary_c) 'src/boundary_probe_$other.dart';\n";

String _hiddenAncestor(String implements) =>
    '\nabstract class _BoundaryProbeBase$implements {}\n'
    'final class _BoundaryProbeHidden extends _BoundaryProbeBase\n'
    '    implements BoundaryNode {}\n';

/// Two declarations named `Item`, both in public signatures.
final _sameNames = <String, String Function(String)>{
  'lib/src/boundary_probe_a.dart': (_) => 'class Item {}\n',
  'lib/src/boundary_probe_b.dart': (_) => 'class Item {}\n',
};

/// A public library using both `Item`s; `boundaryTake` takes [take]'s.
String _items(String take) =>
    "import 'src/boundary_probe_a.dart' as a;\n"
    "import 'src/boundary_probe_b.dart' as b;\n"
    'void boundaryBoth(a.Item x, b.Item y) {}\n'
    'void boundaryTake($take.Item x) {}\n';

/// A class whose type parameter is named `String`; `take` takes the type
/// [prefix] names: `core.` for dart:core's, empty for the type parameter.
String _shadow(String prefix, {String type = 'String'}) =>
    "import 'dart:core' as core;\n"
    'class BoundaryProbe<$type> {\n'
    '  void take($prefix$type x) {}\n'
    '}\n';

/// A default value whose source spans two lines and holds a backslash.
const _multiLine = "void boundaryLines({String s = '''a\nb\\\\n'''}) {}\n";

/// A public library declaring one of each kind the printer handles.
const _fixture = '''
library;

import 'dart:async';

typedef ProbeCallback<T extends Object> =
    Future<T?> Function(int count, {required bool flag, String? label});

abstract base class ProbeBase<T extends num>
    implements Comparable<ProbeBase<T>> {
  const ProbeBase();
  int get id;
}

final class Probe<T extends num> extends ProbeBase<T> with ProbeMixin {
  const Probe(this.value, {this.label = 'x', required this.flag,
      this.limit = 3});
  const factory Probe.redirect(T value, {required bool flag}) = Probe<T>;
  factory Probe.make() => throw UnimplementedError();
  final T value;
  final String label;
  final bool flag;
  final int? limit;
  static late final int cache;
  late final int pending;
  static const int max = 9;
  @override
  int get id => 0;
  set name(String value) {}
  int operator [](int index) => index;
  R map<R extends Object?>(R Function(T) f, {(int, {String s})? record}) =>
      f(value);
  void widen(covariant num x, [List<Map<String, int?>>? rows]) {}
  @override
  int compareTo(ProbeBase<T> other) => 0;
  int _hidden() => 0;
}

mixin ProbeMixin {
  int get mixed => 1;
}

base mixin ProbeOn on ProbeBase<int> {}

enum ProbeKind { a, b }

extension ProbeExtension on Probe<int> {
  int get doubled => 2;
  static int helper() => 1;
}

extension type ProbeId(int raw) implements int {}

extension type ProbeObject(int raw) implements Object {}

sealed class ProbeSealed {}

interface class ProbeInterface {}

abstract mixin class ProbeMixinClass {}

sealed class ProbeShape {}

final class ProbeSquare extends ProbeShape {}

sealed class _ProbeRound implements ProbeShape {}

final class _ProbeCircle extends _ProbeRound {}

int probeFunction<T>(T value, {int? count, (String,)? one}) => 0;

late final String probeLate;

const probeConst = 1;

Never probeNever() => throw StateError('');

dynamic probeDynamic;

void Function()? probeCallback;

FutureOr<int> probeFutureOr() => 1;
''';

const _fixturePrinted = '''
final class Probe<T extends num> extends ProbeBase<T> with ProbeMixin
  Probe.[]: operator(int index) -> int
  Probe.cache: static late final settable field int
  Probe.compareTo: method(ProbeBase<T> other) -> int
  Probe.flag: final field bool
  Probe.id: getter -> int
  Probe.label: final field String
  Probe.limit: final field int?
  Probe.make: factory constructor()
  Probe.map: method<R extends Object?>(R Function(T) f, {(int, {String s})? record}) -> R
  Probe.max: static const field int = 9
  Probe.name=: setter(String value)
  Probe.new: const constructor(T value, {String label = 'x', required bool flag, int? limit = 3})
  Probe.pending: late final settable field int
  Probe.redirect: const factory constructor(T value, {required bool flag}) redirecting
  Probe.value: final field T
  Probe.widen: method(covariant num x, [List<Map<String, int?>>? rows]) -> void
abstract base class ProbeBase<T extends num> implements Comparable<ProbeBase<T>>
  ProbeBase.id: abstract getter -> int
  ProbeBase.new: const constructor()
typedef ProbeCallback<T extends Object> = Future<T?> Function(int, {required bool flag, String? label})
extension ProbeExtension on Probe<int>
  ProbeExtension.doubled: getter -> int
  ProbeExtension.helper: static method() -> int
extension type ProbeId(int raw) implements int
  ProbeId.new: constructor(int raw)
  ProbeId.raw: final field int
interface class ProbeInterface
  ProbeInterface.new: constructor()
enum ProbeKind
  ProbeKind.a: static const enum value #0 ProbeKind
  ProbeKind.b: static const enum value #1 ProbeKind
  ProbeKind.values: static const field List<ProbeKind>
mixin ProbeMixin
  ProbeMixin.mixed: getter -> int
abstract mixin class ProbeMixinClass
  ProbeMixinClass.new: constructor()
extension type ProbeObject(int raw) implements Object
  ProbeObject.new: constructor(int raw)
  ProbeObject.raw: final field int
base mixin ProbeOn on ProbeBase<int>
sealed class ProbeSealed
  ProbeSealed.new: constructor()
  ProbeSealed: permits nothing
sealed class ProbeShape
  ProbeShape.new: constructor()
  ProbeShape: permits final class ProbeSquare extends ProbeShape
  ProbeShape: permits final class _ProbeCircle extends _ProbeRound
  ProbeShape: permits sealed class _ProbeRound implements ProbeShape
final class ProbeSquare extends ProbeShape
  ProbeSquare.new: constructor()
probeCallback: settable variable void Function()?
probeConst: const variable int = 1
probeDynamic: settable variable dynamic
probeFunction: function<T>(T value, {int? count, (String,)? one}) -> int
probeFutureOr: function() -> FutureOr@dart:async<int>
probeLate: late final settable variable String
probeNever: function() -> Never
''';

final List<_Control> _controls = [
  for (final type in ['Hidden', '_Hidden'])
    for (final (position, declaration) in [
      ('return', '$type? leaked() => null;'),
      ('parameter', 'void leaked($type? value) {}'),
      ('field', 'class BoundaryProbe { $type? leaked; }'),
      ('type argument', 'List<$type> leaked() => [];'),
    ])
      _Control(
        '$type in a public $position',
        _Verdict.both,
        'names $type, declared in ',
        {
          'lib/boundary_probe_closure.dart': (_) =>
              "import 'src/boundary_probe_hidden.dart';\n"
              '${type.startsWith('_') ? 'class _Hidden {}\n' : ''}'
              '$declaration\n',
          'lib/src/boundary_probe_hidden.dart': (_) => 'class Hidden {}\n',
        },
        alsoMentions: [
          'which is not exported by boundary_probe_closure.dart',
        ],
      ),
  _Control(
    'private type argument of a private supertype',
    _Verdict.both,
    'names _Hidden, declared in ',
    {
      'lib/boundary_probe_closure.dart': (_) =>
          'class _Hidden {}\n'
          'class _Base<T> {}\n'
          'class BoundaryProbe extends _Base<_Hidden> {}\n',
    },
    alsoMentions: ['which is not exported by boundary_probe_closure.dart'],
  ),
  _Control(
    'used type removed from the export list',
    _Verdict.both,
    'which is not exported by dart_monty.dart',
    {
      'lib/dart_monty.dart': (s) => _replaceOnce(
        s,
        '        SourceRange,\n        SuspendedSnapshot;',
        '        SourceRange;',
      ),
    },
  ),
  const _Control('unchanged package passes', _Verdict.pass, '', {}),
  _Control(
    'dart_monty.dart public symbol added',
    _Verdict.golden,
    '+ boundaryPolicyProbe',
    {
      'lib/dart_monty.dart': (s) => '${s}int boundaryPolicyProbe() => 0;\n',
    },
  ),
  _Control(
    'worker type exported',
    _Verdict.both,
    'exports FrameDecoder',
    {
      'lib/dart_monty.dart': (s) =>
          "${s}export 'src/protocol/frame.dart' show FrameDecoder;\n",
    },
  ),
  _Control(
    'worker library exported with no names shown',
    _Verdict.boundary,
    '> export package:dart_monty/src/protocol/frame.dart',
    {
      'lib/dart_monty.dart': (s) =>
          "${s}export 'src/protocol/frame.dart' show NoSuchName;\n",
    },
  ),
  _Control(
    'worker library exported on a conditional branch only',
    _Verdict.boundary,
    '==true] dart_monty.dart: dart_monty.dart > export '
        'package:dart_monty/src/protocol/frame.dart',
    {
      'lib/dart_monty.dart': (s) =>
          "${s}export 'src/core/mount/abstract_file.dart'\n"
          "    if (dart.library.boundary_probe) 'src/protocol/frame.dart';\n",
    },
  ),
  _Control(
    'proto type selected only when two conditions hold together',
    _Verdict.both,
    'boundary_a==true dart.library.boundary_b==true] dart_monty.dart: '
        'MontyValue.boundaryProbe (signature) names Arena',
    {
      'lib/src/boundary_probe_a.dart': (_) =>
          "export 'boundary_probe_stub.dart'\n"
          "    if (dart.library.boundary_a) 'boundary_probe_b.dart';\n",
      'lib/src/boundary_probe_b.dart': (_) =>
          "export 'boundary_probe_stub.dart'\n"
          "    if (dart.library.boundary_b) 'protocol/proto/monty/v1/monty.pb.dart'"
          ' show Arena;\n',
      'lib/src/boundary_probe_stub.dart': (_) => 'class Arena {}\n',
      'lib/src/protocol/values/monty_value.dart': (s) => _insertAfter(
        _valueAnchor,
        '  boundary_probe.Arena? get boundaryProbe => null;\n',
      )(_insertBefore(_partAnchor, _nestedProbe)(s)),
    },
  ),
  _Control(
    'worker part file declaring an exported name',
    _Verdict.both,
    'exports BoundaryProbePart, declared in '
        'package:dart_monty/src/protocol/arena_boundary_probe_part.dart',
    {
      'lib/src/protocol/arena_boundary_probe_part.dart': (_) =>
          "part of 'values/monty_value.dart';\n"
          'final class BoundaryProbePart {}\n',
      'lib/src/protocol/values/monty_value.dart': _insertAfter(
        _partAnchor,
        "\npart '../arena_boundary_probe_part.dart';",
      ),
      // The show lists name what is public: list the probe too.
      'lib/dart_monty.dart': (s) =>
          "${s}export 'src/protocol/values/monty_value.dart' show BoundaryProbePart;\n",
    },
  ),
  _Control(
    'proto type in a public member signature',
    _Verdict.both,
    'names Arena',
    {
      'lib/src/protocol/values/monty_value.dart': (s) => _insertAfter(
        _valueAnchor,
        '  boundary_probe.Arena? get boundaryProbe => null;\n',
      )(_insertBefore(_partAnchor, _proto)(s)),
    },
  ),
  _Control(
    'proto type behind an unexported package type',
    _Verdict.both,
    'BoundaryProbe.arena (type) names Arena',
    {
      'lib/src/boundary_probe.dart': (_) =>
          '${_proto}class BoundaryProbe { boundary_probe.Arena? arena; }\n',
      'lib/src/protocol/values/monty_value.dart': (s) => _insertAfter(
        _valueAnchor,
        '  BoundaryProbe? get boundaryProbe => null;\n',
      )(_insertBefore(_partAnchor, "import '../../boundary_probe.dart';\n")(s)),
    },
  ),
  _Control(
    'unlisted export',
    _Verdict.golden,
    '+ fileName',
    {
      'lib/dart_monty.dart': (s) =>
          "${s}export 'src/core/mount/file_content.dart';\n",
    },
  ),
  _Control(
    'worker imported for implementation only (allowed)',
    _Verdict.pass,
    '',
    {
      _mountFile: (s) =>
          "import 'package:dart_monty/src/protocol/frame.dart';\n$s"
          'int _boundaryProbe() => Frame.maxLength;\n'
          'Object _boundaryProbeUse() => _boundaryProbe;\n',
    },
    needsImport: true,
  ),
  _Control(
    'public member added',
    _Verdict.golden,
    '+ MemoryFile.boundaryProbe: getter -> int',
    {
      _memoryFile: _insertAfter(
        _memoryAnchor,
        '  int get boundaryProbe => 0;\n',
      ),
    },
  ),
  _Control(
    'public member removed',
    _Verdict.golden,
    '- MemoryFile.boundaryProbe: static const field int',
    {_memoryFile: (s) => s},
    base: {
      _memoryFile: _insertAfter(
        _memoryAnchor,
        '  static const int boundaryProbe = 1;\n',
      ),
    },
  ),
  _Control(
    'constructor removed',
    _Verdict.golden,
    '- MemoryFile.new: constructor(String path, '
        'FileContent content, {int permissions = 0x1A4})',
    {
      _memoryFile: (s) => _replaceOnce(
        s,
        '  MemoryFile(',
        '  MemoryFile.create(',
      ),
    },
    alsoMentions: ['+ MemoryFile.create: constructor('],
  ),
  _Control(
    'parameter renamed',
    _Verdict.golden,
    '+ MemoryFile.new: constructor(String path, '
        'FileContent content, {int mode = 0x1A4})',
    {
      _memoryFile: (s) => _replaceOnce(
        s,
        'this.permissions = 0x1A4',
        'int mode = 0x1A4',
      ),
    },
    alsoMentions: ['- MemoryFile.new: constructor('],
  ),
  _Control(
    'parameter type changed',
    _Verdict.golden,
    '+ MemoryFile.listFromJson: '
        'static method(Iterable<Object?> jsonList) -> List<MemoryFile>',
    {
      _memoryFile: _listProbe(
        'static List<MemoryFile> listFromJson(Iterable<Object?> jsonList)',
      ),
    },
    base: {_memoryFile: _listProbe(_listSignature)},
  ),
  _Control(
    'nullability of a type argument changed',
    _Verdict.golden,
    '+ MemoryFile.listFromJson: '
        'static method(List<Object> jsonList) -> List<MemoryFile>',
    {
      _memoryFile: _listProbe(_listSignature.replaceFirst('Object?', 'Object')),
    },
    base: {_memoryFile: _listProbe(_listSignature)},
  ),
  _Control(
    'default value changed',
    _Verdict.golden,
    '+ MemoryFile.new: constructor(String path, '
        'FileContent content, {int permissions = 0x1ED})',
    {
      _memoryFile: (s) => _replaceOnce(
        s,
        'this.permissions = 0x1A4',
        'this.permissions = 0x1ED',
      ),
    },
  ),
  _Control(
    'const dropped from a constructor',
    _Verdict.golden,
    '+ BoundaryMount.new: constructor({int limit',
    {
      _shapeFile: (_) =>
          _shapeSource.replaceFirst('const BoundaryMount', 'BoundaryMount'),
    },
    base: {_shapeFile: (_) => _shapeSource},
    alsoMentions: ['- BoundaryMount.new: const constructor('],
  ),
  _Control(
    'static member made an instance member',
    _Verdict.golden,
    '+ MemoryFile.listFromJson: '
        'method(List<Object?> jsonList) -> List<MemoryFile>',
    {
      _memoryFile: _listProbe(_listSignature.replaceFirst('static ', '')),
    },
    base: {_memoryFile: _listProbe(_listSignature)},
  ),
  _Control(
    'final class made base',
    _Verdict.golden,
    '+ base class MemoryFile',
    {
      _memoryFile: (s) => _replaceOnce(
        s,
        _memoryAnchor,
        'base class MemoryFile implements AbstractFile {\n',
      ),
    },
    alsoMentions: ['- final class MemoryFile'],
  ),
  _Control(
    'type parameter bound changed',
    _Verdict.golden,
    '+ MemoryFile.boundaryProbe: method<T extends int>(T value) -> T',
    {_memoryFile: _boundProbe('int')},
    base: {_memoryFile: _boundProbe('num')},
    alsoMentions: [
      '- MemoryFile.boundaryProbe: method<T extends num>(T value) -> T',
    ],
  ),
  _Control(
    'private member added (allowed)',
    _Verdict.pass,
    '',
    {
      _memoryFile: _insertAfter(
        _memoryAnchor,
        '  int get _boundaryProbe => 0;\n'
        '  int get boundaryProbeUse => _boundaryProbe;\n',
      ),
    },
    base: {
      _memoryFile: _insertAfter(
        _memoryAnchor,
        '  int get boundaryProbeUse => 0;\n',
      ),
    },
  ),
  _Control(
    'member of a private supertype inherited by a public class',
    _Verdict.golden,
    '+ _BoundaryProbeBase.inherited: getter -> int',
    {_memoryFile: _privateBase('  int get inherited => 0;\n')},
    base: {_memoryFile: _privateBase('')},
  ),
  _Control(
    'implicit setter removed',
    _Verdict.golden,
    '- MemoryFile.boundaryProbe: late final settable field int',
    {
      _memoryFile: _insertAfter(
        _memoryAnchor,
        '  late final int boundaryProbe = 0;\n',
      ),
    },
    base: {
      _memoryFile: _insertAfter(
        _memoryAnchor,
        '  late final int boundaryProbe;\n',
      ),
    },
    alsoMentions: ['+ MemoryFile.boundaryProbe: late final field int'],
  ),
  _Control(
    'parameter switched between two types of one name',
    _Verdict.both,
    '+ boundaryTake: function(Item@src/boundary_probe_b.dart x) -> void',
    {..._sameNames, 'lib/boundary_probe_items.dart': (_) => _items('b')},
    base: {..._sameNames, 'lib/boundary_probe_items.dart': (_) => _items('a')},
    alsoMentions: ['which is not exported by boundary_probe_items.dart'],
  ),
  _Control(
    'extension type no longer implements Object',
    _Verdict.golden,
    '- extension type BoundaryProbe(int raw) implements Object',
    {
      'lib/boundary_probe_ext.dart': (_) =>
          'extension type BoundaryProbe(int raw) {}\n',
    },
    base: {
      'lib/boundary_probe_ext.dart': (_) =>
          'extension type BoundaryProbe(int raw) implements Object {}\n',
    },
  ),
  _Control(
    'parameter switched from a core type to a type parameter of its name',
    _Verdict.golden,
    '- BoundaryProbe.take: method(String@dart:core x) -> void',
    {'lib/boundary_probe_shadow.dart': (_) => _shadow('')},
    base: {'lib/boundary_probe_shadow.dart': (_) => _shadow('core.')},
    alsoMentions: ['+ BoundaryProbe.take: method(String x) -> void'],
  ),
  _Control(
    'parameter switched from Never to a type parameter of its name',
    _Verdict.golden,
    '- BoundaryProbe.take: method(Never@dart:core x) -> void',
    {'lib/boundary_probe_shadow.dart': (_) => _shadow('', type: 'Never')},
    base: {
      'lib/boundary_probe_shadow.dart': (_) => _shadow('core.', type: 'Never'),
    },
    alsoMentions: ['+ BoundaryProbe.take: method(Never x) -> void'],
  ),
  _Control(
    'public library re-exports the other of two same-named types',
    _Verdict.both,
    '+ Item: src/boundary_probe_b.dart',
    {
      ..._sameNames,
      'lib/boundary_probe_items.dart': (_) => _items('a'),
      'lib/boundary_probe_reexport.dart': (_) =>
          "export 'src/boundary_probe_b.dart';\n",
    },
    base: {
      ..._sameNames,
      'lib/boundary_probe_items.dart': (_) => _items('a'),
      'lib/boundary_probe_reexport.dart': (_) =>
          "export 'src/boundary_probe_a.dart';\n",
    },
    alsoMentions: [
      '- Item: src/boundary_probe_a.dart',
      'which is not exported by boundary_probe_items.dart',
    ],
  ),
  _Control(
    'private subtype added to a sealed class',
    _Verdict.golden,
    '+ BoundaryNode: permits final class _BoundaryProbeNode '
        'extends BoundaryNode',
    {_shapeFile: (_) => '$_shapeSource${_hiddenNode('')}'},
    base: {_shapeFile: (_) => _shapeSource},
  ),
  _Control(
    'private subtype of a sealed class stops implementing a public one',
    _Verdict.golden,
    '- BoundaryNode: permits final class _BoundaryProbeNode '
        'extends BoundaryNode implements BoundaryFile',
    {_shapeFile: (_) => '$_shapeSource${_hiddenNode('')}'},
    base: {
      _shapeFile: (_) =>
          '$_shapeSource${_hiddenNode(' implements BoundaryFile')}',
    },
  ),
  _Control(
    'private ancestor of a sealed subtype stops implementing a public type',
    _Verdict.golden,
    '- BoundaryNode: permits via abstract class _BoundaryProbeBase '
        'implements BoundaryFile',
    {_shapeFile: (_) => '$_shapeSource${_hiddenAncestor('')}'},
    base: {
      _shapeFile: (_) =>
          '$_shapeSource${_hiddenAncestor(' implements BoundaryFile')}',
    },
  ),
  _Control(
    'enum values reordered',
    _Verdict.golden,
    '+ BoundaryMode.readWrite: static const enum value #0 BoundaryMode',
    {
      _shapeFile: (_) => _shapeSource.replaceFirst(
        'readOnly, readWrite',
        'readWrite, readOnly',
      ),
    },
    base: {_shapeFile: (_) => _shapeSource},
  ),
  _Control(
    'constant named by a default value changed',
    _Verdict.golden,
    'int limit = defaultLimit (200)',
    {
      _shapeFile: (_) =>
          _shapeSource.replaceFirst('defaultLimit = 100', 'defaultLimit = 200'),
    },
    base: {_shapeFile: (_) => _shapeSource},
  ),
  _Control(
    'conditional exports swap two same-named types between libraries',
    _Verdict.both,
    'boundary_c==true] $_differsFromDefault:   + Item: '
        'src/boundary_probe_b.dart',
    {
      ..._sameNames,
      'lib/boundary_probe_items.dart': (_) => _items('a'),
      'lib/boundary_probe_reexport.dart': (_) => _swapExport('a', 'b'),
      'lib/boundary_probe_reexport2.dart': (_) => _swapExport('b', 'a'),
    },
  ),
  _Control(
    'multi-line default value prints the same with CRLF line endings',
    _Verdict.pass,
    '',
    {
      'lib/boundary_probe_lines.dart': (_) =>
          _multiLine.replaceAll('\n', '\r\n'),
    },
    base: {'lib/boundary_probe_lines.dart': (_) => _multiLine},
  ),
  _Control(
    'multi-line default value round-trips through the golden',
    _Verdict.pass,
    '',
    {'lib/boundary_probe_lines.dart': (_) => _multiLine},
    base: {'lib/boundary_probe_lines.dart': (_) => _multiLine},
    section: (
      'members: boundary_probe_lines.dart',
      r"boundaryLines: function({String s = '''a\nb\\\\n'''}) -> void",
    ),
  ),
  _Control(
    'printer output for a fixture library',
    _Verdict.golden,
    '+ ProbeCallback',
    {'lib/boundary_probe_fixture.dart': (_) => _fixture},
    section: ('members: boundary_probe_fixture.dart', _fixturePrinted),
  ),
  _Control(
    'tool names the analyzer formatter',
    _Verdict.boundary,
    'names the analyzer formatter, getDisplayString at line',
    {},
    toolEdit: (s) => '$s\nString _probe(DartType t) => t.getDisplayString();\n',
  ),
  _Control(
    'name added to an exported file stays out behind its show list',
    _Verdict.pass,
    '',
    {
      _mountFile: (s) => '${s}int boundaryShown() => 0;\n',
    },
  ),
  const _Control(
    'post-cutover: unchanged package passes',
    _Verdict.pass,
    '',
    {},
    postCutover: true,
  ),
  _Control(
    'post-cutover: allowlisted worker name exported',
    _Verdict.pass,
    '',
    _limitsExported,
    base: _limitsExported,
    section: ('members: src/core/resource_limits.dart', _limitsPrinted),
    postCutover: true,
  ),
  _Control(
    'post-cutover: worker name not on the allowlist',
    _Verdict.both,
    'dart_monty.dart: exports PoolOptions, declared in '
        'package:dart_monty/src/core/worker_pool.dart, which is '
        'not on the allowlist',
    _poolOptionsExported,
    postCutover: true,
  ),
  _Control(
    'post-cutover: proto type in an allowlisted worker signature',
    _Verdict.boundary,
    'dart_monty.dart: ResourceLimits.boundaryLeak (type) names '
        'ResourceLimits, declared in '
        'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart',
    _limitsLeaked,
    base: _limitsLeaked,
    postCutover: true,
  ),
  _Control(
    'post-cutover: internal-for-good worker library exported',
    _Verdict.boundary,
    'dart_monty.dart: exports FrameDecoder, declared in '
        'package:dart_monty/src/protocol/frame.dart',
    _frameExported,
    base: _frameExported,
    alsoMentions: [_frameDirective],
    postCutover: true,
  ),
];

/// The export-directive violation for [_frameExported].
const _frameDirective =
    'dart_monty.dart > export '
    'package:dart_monty/src/protocol/frame.dart';

/// The worker's `ResourceLimits` exported from the main library.
final Map<String, String Function(String)> _limitsExported = {
  'lib/dart_monty.dart': (String s) =>
      "${s}export 'src/core/resource_limits.dart' show ResourceLimits;\n",
};

/// An internal worker record exported, which the golden does not list.
final Map<String, String Function(String)> _poolOptionsExported = {
  'lib/dart_monty.dart': (String s) =>
      "${s}export 'src/core/worker_pool.dart' show PoolOptions;\n",
};

/// As [_limitsExported], with a public field typed by the protobuf class.
final Map<String, String Function(String)> _limitsLeaked = {
  ..._limitsExported,
  'lib/src/core/resource_limits.dart': _insertAfter(
    'final class ResourceLimits {\n',
    '  final pb.ResourceLimits? boundaryLeak = null;\n',
  ),
};

/// The frame scanner's decoder exported from the main library.
final Map<String, String Function(String)> _frameExported = {
  'lib/dart_monty.dart': (String s) =>
      "${s}export 'src/protocol/frame.dart' show FrameDecoder;\n",
};

/// ResourceLimits as the member golden prints it once exported: without the
/// internal validate and toProto, which its extension holds.
const _limitsPrinted = '''
final class ResourceLimits
  ResourceLimits.==: operator(Object other) -> bool
  ResourceLimits.gcInterval: final field int?
  ResourceLimits.hashCode: getter -> int
  ResourceLimits.maxFeedDuration: final field Duration?
  ResourceLimits.maxMemory: final field int?
  ResourceLimits.maxRecursionDepth: final field int?
  ResourceLimits.maxSuspensions: final field int?
  ResourceLimits.maxTotalSleep: final field Duration?
  ResourceLimits.maxTurnDuration: final field Duration?
  ResourceLimits.new: const constructor({Duration? maxFeedDuration, Duration? maxTurnDuration, int? maxMemory, int? gcInterval, int? maxRecursionDepth, int? maxSuspensions, Duration? maxTotalSleep})
''';

/// The self-test. [shard] `i/n` runs the controls whose position in
/// [_controls] is congruent to `i` mod `n`, so CI can run the n shards in
/// parallel jobs: together they are every control exactly once.
Future<int> _selfTest(
  String root, {
  String only = '',
  String shard = '',
}) async {
  final golden = File('$root/$_goldenPath').readAsStringSync();
  var index = 0;
  var count = 1;
  if (shard.isNotEmpty) {
    final parts = shard.split('/');
    final i = parts.length == 2 ? int.tryParse(parts.firstOrNull ?? '') : null;
    final n = parts.length == 2
        ? int.tryParse(parts.elementAtOrNull(1) ?? '')
        : null;
    if (i == null ||
        n == null ||
        n < 1 ||
        n > _controls.length ||
        i < 0 ||
        i >= n) {
      stderr.writeln(
        'bad shard "$shard": want i/n with 0 <= i < n <= ${_controls.length}',
      );

      return 2;
    }
    index = i;
    count = n;
  }
  final controls = [
    for (final (position, control) in _controls.indexed)
      if (control.name.contains(only) && position % count == index) control,
  ];
  if (controls.isEmpty) {
    stderr.writeln('no control name contains "$only"');

    return 2;
  }
  var failures = 0;
  for (final control in controls) {
    final problem = await _runControl(root, golden, control);
    stdout.writeln('${problem == null ? 'PASS' : 'FAIL'}  ${control.name}');
    if (problem != null) {
      stdout.writeln('      $problem');
      failures++;
    }
  }
  stdout.writeln(
    failures == 0
        ? 'EXPORT BOUNDARY SELF-TEST GREEN (${controls.length} of '
              '${_controls.length} controls, shard $index/$count)'
        : 'EXPORT BOUNDARY SELF-TEST RED ($failures failed)',
  );

  return failures == 0 ? 0 : 1;
}

/// Runs one control; returns why it failed, or null.
Future<String?> _runControl(
  String root,
  String committed,
  _Control control,
) async {
  final golden = switch (control.base) {
    null => committed,
    final base => _renderGolden(
      (await _analyzeBoundary(
        root,
        _overlay(root, base),
        const _Boundary.postCutover({}),
      )).sections,
    ),
  };
  final report = await _analyzeBoundary(
    root,
    _overlay(root, control.edits),
    _Boundary.postCutover(_allowlist(golden)),
  );
  final source = _toolSource(root);
  _checkToolSource(control.toolEdit?.call(source) ?? source, report);
  final diff = _diffGolden(golden, report.sections);
  final output = [...report.violations, ...diff].join('\n');
  final verdict = switch ((report.violations.isEmpty, diff.isEmpty)) {
    (true, true) => _Verdict.pass,
    (true, false) => _Verdict.golden,
    (false, true) => _Verdict.boundary,
    (false, false) => _Verdict.both,
  };
  if (verdict != control.verdict) {
    return 'expected ${control.verdict.name}, got ${verdict.name}:\n$output';
  }
  if (control.needsImport && report.importOnly.isEmpty) {
    return 'no worker library was reached by import: the control is vacuous';
  }
  if (control.section case (final key, final expected)?) {
    final printed = (report.members[key] ?? const []).join('\n');
    if (printed != expected.trim()) {
      return 'section [$key] printed:\n$printed\nexpected:\n${expected.trim()}';
    }
  }
  for (final text in [control.mentions, ...control.alsoMentions]) {
    if (!output.contains(text)) {
      return 'output does not mention "$text":\n$output';
    }
  }

  return null;
}

/// The package as [edits] change it, in memory.
OverlayResourceProvider _overlay(
  String root,
  Map<String, String Function(String original)> edits,
) {
  final provider = OverlayResourceProvider(PhysicalResourceProvider.INSTANCE);
  for (final MapEntry(:key, :value) in edits.entries) {
    final file = File('$root/$key');
    final original = file.existsSync() ? file.readAsStringSync() : '';
    provider.setOverlay(
      file.path,
      content: value(original),
      modificationStamp: 0,
    );
  }

  return provider;
}
