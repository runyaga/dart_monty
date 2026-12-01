part of 'source_mount_table.dart';

/// The most entries one scan may examine.
///
/// The count bounds the work of a pattern that revisits a listing, such as
/// `*/**/*/**/*`.
const int _maxScanVisits = 10000000;

/// The bytes one glob state costs beside its path.
///
/// The state holds a slot on the stack and one in the seen set, plus the
/// path's reference counts.
const int _scanStateOverhead = 80;

/// The depth that reads the whole tree.
const int _noDepthLimit = -1;

/// One scan over the mounts' leases.
///
/// The scan holds what one call reads: the bytes it charged, the entries it
/// recorded and the listings it memoized. The leases stay with the table.
final class _SourceMountScan {
  _SourceMountScan({
    required this.mounts,
    required this.root,
    required this.limit,
  });

  /// The mounts the scan reads through, longest virtual path first.
  final List<_SourceMount> mounts;

  /// The virtual path of the scan root, without a trailing separator.
  final String root;

  /// The memory limit of the root mount, which every charge is measured
  /// against.
  final int limit;

  /// The bytes the scan charged so far.
  int used = 0;

  /// The entries the scan examined so far.
  int visits = 0;

  /// The listings the scan read, by normalized relative directory; a null
  /// value is a directory it could not read.
  final Map<String, List<_ScanChild>?> listed = <String, List<_ScanChild>?>{};

  /// The entries the scan recorded, by normalized relative path.
  final Map<String, _ScanInfo> entries = <String, _ScanInfo>{};

  /// The most matches the scan can hold: as many as the entries it read.
  int get matchCapacity => entries.length;

  /// The virtual path of [relative] below the scan root.
  String virtualPath(String relative) {
    if (relative.isEmpty) {
      return root.isEmpty ? '/' : root;
    }

    return root.isEmpty ? '/$relative' : '$root/$relative';
  }

  /// Lists the children of the directory at [dir], or null when it cannot be
  /// listed.
  ///
  /// The listings are memoized, so a directory is read at most once, however
  /// many pattern states reach it.
  List<_ScanChild>? list(String dir) {
    final normalized = _normalizeRelative(dir);
    if (normalized == null) {
      return null;
    }
    if (listed.containsKey(normalized)) {
      return listed[normalized];
    }
    final info = lookup(normalized);
    if (info == null || !info.isDir) {
      listed[normalized] = null;

      return null;
    }
    final children = _readChildren(normalized);
    listed[normalized] = children;
    for (final child in children ?? const <_ScanChild>[]) {
      entries[_join(normalized, child.name)] = child.info;
    }

    return children;
  }

  /// Describes the entry at [path], or null when nothing is there.
  ///
  /// An entry the scan recorded is answered from the record; a path it has
  /// not seen is looked up, and the lookup is charged.
  _ScanInfo? lookup(String path) {
    final normalized = _normalizeRelative(path);
    if (normalized == null) {
      return null;
    }
    final recorded = entries[normalized];
    if (recorded != null) {
      return recorded;
    }
    final info = _describe(normalized);
    if (info == null) {
      return null;
    }
    entries[normalized] = info;
    charge(_textBytes(normalized) + _listingEntryMemoryUsage);

    return info;
  }

  /// Charges [bytes] to the scan's budget.
  ///
  /// The whole scan is charged to the root mount's budget, so a mount nested
  /// below the root cannot spend what the root does not have.
  void charge(int bytes) {
    used += bytes;
    if (used > limit) {
      throw _ScanFailure(_memoryFailure(limit));
    }
  }

  /// Counts one examined entry.
  void visit() {
    visits += 1;
    if (visits > _maxScanVisits) {
      throw const _ScanFailure(_scanLimitFailure);
    }
  }

  /// The kind of the entry at [relative], or null when nothing is there.
  _ScanInfo? _describe(String relative) {
    final path = normalizeVirtualPath(virtualPath(relative));
    final mount = _mountFor(mounts, path);
    if (mount == null) {
      return null;
    }

    return _describeOn(mount, path);
  }

  /// The children of the directory at [relative], typed as a listing.
  ///
  /// The listing is built before its entries are charged, so it gets only
  /// what is left of the budget.
  List<_ScanChild>? _readChildren(String relative) {
    final path = normalizeVirtualPath(virtualPath(relative));
    final mount = _mountFor(mounts, path);
    if (mount == null) {
      return null;
    }
    final listing = _boundedChildren(
      mount,
      _relativeMountPath(path, mount.virtualPath),
      limit - used,
    );
    if (listing == null) throw _ScanFailure(_memoryFailure(limit));
    final names = listing;
    final scanned = <_ScanChild>[];
    for (final name in names) {
      charge(
        _textBytes(relative) + 1 + _textBytes(name) + _listingEntryMemoryUsage,
      );
      scanned.add((name: name, info: _childInfo(name, path)));
    }
    scanned.sort(_compareChildren);

    return scanned;
  }

  /// The child at [parent] resolves through its longest matching mount.
  _ScanInfo _childInfo(String name, String parent) {
    final normalized = normalizeVirtualPath('$parent/$name');
    final mount = _mountFor(mounts, normalized);

    return mount == null
        ? _absentEntry
        : _describeOn(mount, normalized) ?? _absentEntry;
  }

  /// The kind of the entry at the normalized [path] on [mount], or null when
  /// nothing is there.
  _ScanInfo? _describeOn(_SourceMount mount, String path) {
    final entry = _overlayVisibleEntry(
      mount,
      _relativeMountPath(path, mount.virtualPath),
    );
    if (entry == null) {
      return null;
    }

    return (
      isDir: entry.isDirectory,
      isFile: !entry.isDirectory,
      isSymlink: false,
    );
  }
}

/// The pending states and the matches of one glob run.
final class _ScanRun {
  _ScanRun(this.scan);

  /// The scan the run reads through.
  final _SourceMountScan scan;

  /// The states still to process.
  final List<_ScanState> stack = <_ScanState>[];

  /// Every state ever queued, so each is processed once.
  final Set<_ScanState> seen = <_ScanState>{};

  /// The matches, until they outgrow the entries the scan read.
  final List<String> out = <String>[];

  /// Whether the matches are still collected.
  bool collecting = true;

  /// Queues the state at [index] with the path [path], unless it was queued
  /// before.
  ///
  /// The path is normalized and keeps a trailing separator; a path that
  /// climbs above the root is dropped. Each new state is charged to the
  /// scan: it stays held in the seen set until the run ends.
  void push(int index, String path, {required bool exists}) {
    final trimmed = _trimTrailingSlashes(path);
    final normalized = _normalizeRelative(trimmed);
    if (normalized == null) {
      return;
    }
    final state = (
      index: index,
      path: _statePath(normalized, trimmed, path),
      exists: exists,
    );
    if (seen.contains(state)) {
      return;
    }
    scan.charge(_scanStateOverhead + _textBytes(state.path));
    seen.add(state);
    stack.add(state);
  }

  /// Records a match, or stops collecting once the scan would hold one too
  /// many.
  void emit(String path) {
    if (!collecting) {
      return;
    }
    if (out.length >= scan.matchCapacity) {
      collecting = false;

      return;
    }
    out.add(path);
  }
}

/// The failure a scan raises, as its budget or its visit cap is reached.
final class _ScanFailure implements Exception {
  const _ScanFailure(this.failure);

  /// The failure the scan answers with.
  final MountFailure failure;

  @override
  String toString() => failure.message;
}

/// The kind of one entry of a scan.
typedef _ScanInfo = ({bool isDir, bool isFile, bool isSymlink});

/// One child of a listed directory.
typedef _ScanChild = ({String name, _ScanInfo info});

/// The state of one glob pattern: the part it reached, the path so far and
/// whether the path is known to exist.
typedef _ScanState = ({int index, String path, bool exists});

/// How a pattern compares its names.
///
/// A pattern that names its case sensitivity lists even its literal parts,
/// since it cannot know the filesystem's own rule.
typedef _Sensitivity = ({bool pedantic, bool sensitive});

/// The matcher of one path segment, as `fnmatch` reads it.
typedef _SegmentMatcher = bool Function(String name);

/// The matcher of the parts a `**` covers, as `glob.translate` compiles them.
typedef _MultiMatcher = bool Function(String path);

/// What a compiled pattern step does.
enum _ScanStepKind { exists, special, literal, wildcard, recursive }

/// One compiled step of a glob pattern.
///
/// The step says what one pattern part does: `exists` yields the path when it
/// is there, `special` appends the part, `literal` appends the joined parts,
/// `wildcard` lists a directory, and `recursive` descends.
typedef _ScanStep = ({
  _ScanStepKind kind,
  int next,
  String joined,
  _SegmentMatcher? segment,
  _MultiMatcher? recursive,
});

/// The entry of a path that is not there.
const _ScanInfo _absentEntry = (isDir: false, isFile: false, isSymlink: false);

/// Answers a scan call from the trees the mounts hold.
///
/// A root no mount covers is declined, so the fallback serves it.
Uint8List? _answerScan(
  List<_SourceMount> mounts,
  pb.OsCall call,
  _SourceRequest request,
) {
  final rootMount = _mountFor(mounts, normalizeVirtualPath(request.path));
  if (rootMount == null) {
    return null;
  }
  final scan = call.scan;
  final pattern = scan.pattern.toList();
  if (pattern.isNotEmpty) {
    final failure = _patternFailure(pattern);
    if (failure != null) {
      return _failureReply(call.callId, failure, existence: false);
    }
  }
  final source = _SourceMountScan(
    mounts: mounts,
    root: _trimTrailingSlashes(request.path),
    limit: _availableMemory(rootMount),
  );
  try {
    final reply = _collectScan(source, scan);
    if (reply == null) {
      return _failureReply(
        call.callId,
        _missingFile(request.path),
        existence: false,
      );
    }

    return _valueReply(call.callId, reply);
  } on _ScanFailure catch (failure) {
    return _failureReply(call.callId, failure.failure, existence: false);
  }
}

/// The reply the scan answers with, or null when its root is not there.
MontyValue? _collectScan(_SourceMountScan source, pb.OsCall_Scan scan) {
  final root = source.lookup('');
  if (root == null) {
    return null;
  }
  if (root.isDir) {
    final pattern = scan.pattern.toList();
    if (pattern.isNotEmpty) {
      final matches = _selectMatches(source, pattern, scan);
      if (matches != null) {
        return _matchesReply(matches);
      }
    } else {
      _walkToDepth(source, scan);
    }
  }

  return _treeReply(source);
}

/// The reply that carries the matches of a pattern.
MontyValue _matchesReply(List<String> matches) => MontyDict([
  (
    const MontyString('matches'),
    MontyList([for (final match in matches) MontyString(match)]),
  ),
]);

/// The reply that carries the entries the scan read.
///
/// The entries are ordered by their path, as the pinned reader orders them.
MontyValue _treeReply(_SourceMountScan source) {
  final entries = source.entries.entries.toList()
    ..sort((left, right) => _comparePaths(left.key, right.key));

  return MontyList([
    for (final entry in entries)
      MontyTuple([
        MontyString(entry.key),
        MontyBool(entry.value.isDir),
        MontyBool(entry.value.isFile),
        MontyBool(entry.value.isSymlink),
      ]),
  ]);
}

/// Reads the tree below the scan root, as deep as the call names.
///
/// The directories are read depth first; a directory at the depth limit is
/// not read at all.
void _walkToDepth(_SourceMountScan source, pb.OsCall_Scan scan) {
  final maxDepth = scan.hasMaxDepth() ? scan.maxDepth : _noDepthLimit;
  final followSymlinks = scan.followSymlinks;
  final stack = [('', 0)];
  while (stack.isNotEmpty) {
    final (dir, depth) = stack.removeLast();
    if (maxDepth != _noDepthLimit && depth >= maxDepth) {
      continue;
    }
    final children = source.list(dir) ?? const <_ScanChild>[];
    for (final child in children) {
      source.visit();
      final info = child.info;
      if (info.isDir && (followSymlinks || !info.isSymlink)) {
        stack.add((_join(dir, child.name), depth + 1));
      }
    }
  }
}

/// The matches of the pattern, relative to the scan root.
///
/// The matches are null when they outgrew the entries the scan read; the
/// reply then carries the tree instead.
List<String>? _selectMatches(
  _SourceMountScan source,
  List<String> pattern,
  pb.OsCall_Scan scan,
) {
  final sensitivity = scan.hasCaseSensitive()
      ? (pedantic: true, sensitive: scan.caseSensitive)
      : (pedantic: false, sensitive: true);
  final recurseSymlinks = scan.recurseSymlinks;
  final steps = _compileSteps(pattern, sensitivity, recurseSymlinks);
  final run = _ScanRun(source);
  _runSteps(steps, pattern, recurseSymlinks, run);

  return run.collecting ? run.out : null;
}

/// The loop that selects the matches.
void _runSteps(
  List<_ScanStep?> steps,
  List<String> pattern,
  bool recurseSymlinks,
  _ScanRun run,
) {
  run.push(0, '', exists: false);
  while (run.stack.isNotEmpty) {
    final state = run.stack.removeLast();
    final step = steps.elementAtOrNull(state.index);
    if (step == null) {
      continue;
    }
    switch (step.kind) {
      case _ScanStepKind.exists:
        if (state.exists || _lexists(state.path, run.scan)) {
          run.emit(state.path);
        }
      case _ScanStepKind.special:
        run.push(
          state.index + 1,
          _specialPath(state.path, pattern, state.index),
          exists: state.exists,
        );
      case _ScanStepKind.literal:
        run.push(step.next, '${state.path}${step.joined}', exists: false);
      case _ScanStepKind.wildcard:
        _runWildcard(step, pattern, state, run);
      case _ScanStepKind.recursive:
        _runRecursive(step, pattern, recurseSymlinks, state, run);
    }
  }
}

/// Runs a wildcard step: the directory is listed and the children whose name
/// matches are kept.
void _runWildcard(
  _ScanStep step,
  List<String> pattern,
  _ScanState state,
  _ScanRun run,
) {
  final dirOnly = step.next < pattern.length;
  final children =
      run.scan.list(_trimTrailingSlashes(state.path)) ?? const <_ScanChild>[];
  for (final child in children) {
    run.scan.visit();
    final matcher = step.segment;
    if (matcher != null && !matcher(child.name)) {
      continue;
    }
    final entry = _join(state.path, child.name);
    if (!dirOnly) {
      run.emit(entry);
    } else if (child.info.isDir) {
      run.push(step.next, '$entry/', exists: true);
    }
  }
}

/// Runs a `**` step: the path itself, then each descendant, depth first.
void _runRecursive(
  _ScanStep step,
  List<String> pattern,
  bool recurseSymlinks,
  _ScanState state,
  _ScanRun run,
) {
  final dirOnly = step.next < pattern.length;
  final matcher = step.recursive;
  if (_matchesRoot(matcher)) {
    run.push(step.next, state.path, exists: state.exists);
  }
  final dirs = [state.path];
  while (dirs.isNotEmpty) {
    final dir = dirs.removeLast();
    final children =
        run.scan.list(_trimTrailingSlashes(dir)) ?? const <_ScanChild>[];
    for (final child in children) {
      run.scan.visit();
      final isDir = _isScannedDir(child.info, recurseSymlinks);
      if (!isDir && dirOnly) {
        continue;
      }
      final entry = _join(dir, child.name);
      final path = _recursivePath(entry, dirOnly);
      if (isDir) {
        dirs.add(path);
      }
      if (!_recursiveMatches(matcher, entry, state.path)) {
        continue;
      }
      _emitRecursive(step.next, path, dirOnly, run);
    }
  }
}

/// Whether the entry is a directory the scan reads into.
bool _isScannedDir(_ScanInfo info, bool recurseSymlinks) =>
    info.isDir && (recurseSymlinks || !info.isSymlink);

/// Whether the path itself matches the parts a `**` covers.
bool _matchesRoot(_MultiMatcher? matcher) => matcher == null || matcher('');

/// The path a `**` step records: a directory keeps its separator.
String _recursivePath(String entry, bool dirOnly) =>
    dirOnly ? '$entry/' : entry;

/// Whether the entry matches the parts a `**` covers.
bool _recursiveMatches(_MultiMatcher? matcher, String entry, String root) =>
    matcher == null || matcher(entry.substring(root.length));

/// Records the path a `**` step matched.
void _emitRecursive(int next, String path, bool dirOnly, _ScanRun run) {
  if (dirOnly) {
    run.push(next, path, exists: true);

    return;
  }
  run.emit(path);
}

/// The path of a special part, as the selector appends it.
String _specialPath(String path, List<String> pattern, int index) {
  final part = pattern.elementAtOrNull(index) ?? '';
  if (index + 1 < pattern.length) {
    return '$path$part/';
  }

  return '$path$part';
}

/// Whether the path is there, as `os.path.lexists` reads it.
///
/// A trailing separator, and the root itself, require a directory.
bool _lexists(String path, _SourceMountScan source) {
  final info = source.lookup(_trimTrailingSlashes(path));
  if (path.isEmpty || path.endsWith('/')) {
    return info != null && info.isDir;
  }

  return info != null;
}

/// The steps of the pattern, compiled once.
///
/// Only the steps reachable from the first part are compiled: each step
/// consumes the parts it covers.
List<_ScanStep?> _compileSteps(
  List<String> pattern,
  _Sensitivity sensitivity,
  bool recurseSymlinks,
) {
  final steps = List<_ScanStep?>.filled(pattern.length + 1, null);

  var index = 0;
  while (true) {
    final step = _compileStep(pattern, index, sensitivity, recurseSymlinks);
    steps[index] = step;
    final next = switch (step.kind) {
      _ScanStepKind.exists => null,
      _ScanStepKind.special => index + 1,
      _ScanStepKind.literal ||
      _ScanStepKind.wildcard ||
      _ScanStepKind.recursive => step.next,
    };
    if (next == null) {
      break;
    }
    index = next;
  }

  return steps;
}

/// What the part at [index] does, as CPython's selector does.
_ScanStep _compileStep(
  List<String> pattern,
  int index,
  _Sensitivity sensitivity,
  bool recurseSymlinks,
) {
  final part = pattern.elementAtOrNull(index);
  if (part == null) {
    return (
      kind: _ScanStepKind.exists,
      next: index + 1,
      joined: '',
      segment: null,
      recursive: null,
    );
  }
  if (part == '**') {
    return _compileRecursive(pattern, index, sensitivity, recurseSymlinks);
  }
  if (_isSpecial(part)) {
    return (
      kind: _ScanStepKind.special,
      next: index + 1,
      joined: '',
      segment: null,
      recursive: null,
    );
  }
  if (!sensitivity.pedantic && !_hasMagic(part)) {
    return _compileLiteral(pattern, index, part);
  }

  return (
    kind: _ScanStepKind.wildcard,
    next: index + 1,
    joined: '',
    segment: part == '*' ? null : _compileSegment(part, sensitivity.sensitive),
    recursive: null,
  );
}

/// The step of a `**` part.
///
/// The parts after it are merged into one matcher when symlinks are
/// followed, as CPython does.
_ScanStep _compileRecursive(
  List<String> pattern,
  int index,
  _Sensitivity sensitivity,
  bool recurseSymlinks,
) {
  var next = index + 1;
  while (pattern.elementAtOrNull(next) == '**') {
    next += 1;
  }
  final merged = <String>[];
  if (recurseSymlinks) {
    while (true) {
      final part = pattern.elementAtOrNull(next);
      if (part == null || _isSpecial(part)) {
        break;
      }
      merged.add(part);
      next += 1;
    }
  }

  return (
    kind: _ScanStepKind.recursive,
    next: next,
    joined: '',
    segment: null,
    recursive: merged.isEmpty
        ? null
        : _compileParts(merged, sensitivity.sensitive),
  );
}

/// The step of a literal part: the parts after it that hold no wildcard are
/// joined with it.
_ScanStep _compileLiteral(List<String> pattern, int index, String part) {
  final joined = StringBuffer(part);
  var next = index + 1;
  while (true) {
    final following = pattern.elementAtOrNull(next);
    if (following == null || _hasMagic(following)) {
      break;
    }
    joined.write('/$following');
    next += 1;
  }
  if (next < pattern.length) {
    joined.write('/');
  }

  return (
    kind: _ScanStepKind.literal,
    next: next,
    joined: joined.toString(),
    segment: null,
    recursive: null,
  );
}

/// The matcher of one path segment, as `fnmatch` reads it.
///
/// The pattern is read as `fnmatch` reads it: `*` matches a run of
/// characters, `?` one character, and `[...]` one character of a set. The
/// match backtracks over `*` only, so it costs the pattern's length times the
/// name's.
_SegmentMatcher _compileSegment(String pattern, bool caseSensitive) {
  final runes = pattern.runes.toList();

  return (name) => _segmentMatches(runes, name.runes.toList(), caseSensitive);
}

/// Whether the name matches the pattern.
///
/// The pattern is matched against the name character by character; a `*`
/// absorbs the characters it covers and gives them back one at a time.
bool _segmentMatches(
  List<int> pattern,
  List<int> name,
  bool caseSensitive,
) {
  var patternIndex = 0;
  var nameIndex = 0;
  var starPattern = -1;
  var starName = -1;
  while (nameIndex < name.length) {
    if (_runeAt(pattern, patternIndex) == _star) {
      starPattern = patternIndex;
      starName = nameIndex;
      patternIndex += 1;
      continue;
    }
    final matched = _patternMatches(
      pattern,
      patternIndex,
      _runeAt(name, nameIndex),
      caseSensitive,
    );
    if (matched > 0) {
      patternIndex += matched;
      nameIndex += 1;
      continue;
    }
    if (starPattern < 0) {
      return false;
    }
    starName += 1;
    nameIndex = starName;
    patternIndex = starPattern + 1;
  }
  while (_runeAt(pattern, patternIndex) == _star) {
    patternIndex += 1;
  }

  return patternIndex == pattern.length;
}

/// The character at [index], or -1 when the list is shorter.
int _runeAt(List<int> runes, int index) => runes.elementAtOrNull(index) ?? -1;

/// The number of pattern characters the match at [index] consumes, or zero
/// when the pattern does not match the character.
int _patternMatches(
  List<int> pattern,
  int index,
  int character,
  bool caseSensitive,
) {
  if (index >= pattern.length) {
    return 0;
  }
  final code = _runeAt(pattern, index);
  if (code == _star) {
    return 0;
  }
  if (code == _question) {
    return 1;
  }
  if (code != _bracket) {
    return _characterMatches(code, character, caseSensitive) ? 1 : 0;
  }
  final parsed = _parseClass(pattern, index + 1);
  if (parsed == null) {
    return _characterMatches(code, character, caseSensitive) ? 1 : 0;
  }
  final (:negated, :items, :end) = parsed;
  if (_classMatches(items, character, caseSensitive) == negated) {
    return 0;
  }

  return end - index;
}

/// The class that starts at [start], its items and the index after it.
///
/// A leading `!` negates the class and a `]` straight after it is literal.
/// Each `a-b` is a range; a `-` that cannot start one is literal.
({bool negated, List<(int, int)> items, int end})? _parseClass(
  List<int> pattern,
  int start,
) {
  final end = _classEnd(pattern, start);
  if (end < 0) {
    return null;
  }
  final body = pattern.sublist(start, end);
  final negated = body.isNotEmpty && body.first == _bang;

  return (negated: negated, items: _classItems(body, negated), end: end + 1);
}

/// The index after the class that starts at [start], or -1 when the class is
/// not closed.
int _classEnd(List<int> pattern, int start) {
  var end = start;
  if (_runeAt(pattern, end) == _bang) {
    end += 1;
  }
  if (_runeAt(pattern, end) == _bracketEnd) {
    end += 1;
  }
  while (_runeAt(pattern, end) != _bracketEnd) {
    end += 1;
    if (end > pattern.length) {
      return -1;
    }
  }

  return end;
}

/// The ranges of the class body.
List<(int, int)> _classItems(List<int> body, bool negated) {
  final items = <(int, int)>[];
  var index = negated ? 1 : 0;
  while (index < body.length) {
    final low = _runeAt(body, index);
    if (index + 2 < body.length && _runeAt(body, index + 1) == _dash) {
      items.add((low, _runeAt(body, index + 2)));
      index += 3;
      continue;
    }
    items.add((low, low));
    index += 1;
  }

  return items;
}

/// Whether the character is one of the class's items.
///
/// The case-folded forms of the character are tried as well, so a set of
/// letters matches either case.
bool _classMatches(
  List<(int, int)> items,
  int character,
  bool caseSensitive,
) {
  if (_inItems(items, character)) {
    return true;
  }
  if (caseSensitive) {
    return false;
  }
  final lower = _simpleLower(character);
  final upper = _simpleUpper(lower);
  final folded = _simpleLower(_simpleUpper(character));

  return _inItems(items, lower) ||
      _inItems(items, upper) ||
      _inItems(items, folded);
}

/// Whether the character is in one of the class's ranges.
bool _inItems(List<(int, int)> items, int character) {
  for (final (low, high) in items) {
    if (character >= low && character <= high) {
      return true;
    }
  }

  return false;
}

/// Whether the character is the expected one.
///
/// The comparison folds the case when the pattern says so, and tries the
/// variants `re.IGNORECASE` compares.
bool _characterMatches(int expected, int character, bool caseSensitive) {
  if (expected == character) {
    return true;
  }
  if (caseSensitive) {
    return false;
  }
  for (final variant in _variants(character)) {
    if (variant == expected ||
        _simpleLower(expected) == _simpleLower(variant)) {
      return true;
    }
  }

  return false;
}

/// The variants of a character, as `re.IGNORECASE` compares them.
///
/// The variants are the character itself, its lowercase, that lowercase's
/// uppercase and its uppercase's lowercase.
List<int> _variants(int character) {
  final lower = _simpleLower(character);

  return [
    character,
    lower,
    _simpleUpper(lower),
    _simpleLower(_simpleUpper(character)),
  ];
}

/// The lowercase of a character, as `re.IGNORECASE` compares it.
///
/// The one multi-character lowercase maps to its first character.
int _simpleLower(int character) {
  final lower = String.fromCharCodes([character]).toLowerCase().runes;

  return lower.firstOrNull ?? character;
}

/// The uppercase counterpart of a character.
///
/// A character with more than one uppercase form keeps itself.
int _simpleUpper(int character) {
  final upper = String.fromCharCodes([character]).toUpperCase().runes;

  return upper.length == 1 ? (upper.firstOrNull ?? character) : character;
}

/// The matcher of the parts a `**` covers.
///
/// The parts are matched against the path segment by segment; a `**` part
/// matches any number of segments, and the last one needs at least one.
_MultiMatcher _compileParts(List<String> parts, bool caseSensitive) {
  final matchers = <_SegmentMatcher?>[
    null,
    for (final part in parts)
      if (part == '**') null else _compileSegment(part, caseSensitive),
  ];

  return (path) => _partsMatch(matchers, path);
}

/// Whether the path matches the parts.
bool _partsMatch(List<_SegmentMatcher?> parts, String path) {
  final segments = path.isEmpty ? const <String>[] : path.split('/');
  var reachable = List.filled(segments.length + 1, false);
  reachable[0] = true;
  for (var index = 0; index < parts.length; index++) {
    final matcher = parts[index];
    reachable = matcher == null
        ? _anySegments(reachable, index + 1 == parts.length)
        : _matchingSegments(reachable, segments, matcher);
  }

  return reachable.elementAtOrNull(segments.length) ?? false;
}

/// The reachable positions after a `**` part.
///
/// The last `**` needs at least one segment.
List<bool> _anySegments(List<bool> reachable, bool atLeastOne) {
  final next = List.filled(reachable.length, false);
  var any = false;
  for (var position = 0; position < next.length; position++) {
    final reached = reachable.elementAtOrNull(position) ?? false;
    if (!atLeastOne) {
      any = any || reached;
    }
    next[position] = any;
    if (atLeastOne) {
      any = any || reached;
    }
  }

  return next;
}

/// The reachable positions after a part that names a segment.
List<bool> _matchingSegments(
  List<bool> reachable,
  List<String> segments,
  _SegmentMatcher matcher,
) {
  final next = List.filled(reachable.length, false);
  for (var position = 0; position < segments.length; position++) {
    final reached = reachable.elementAtOrNull(position) ?? false;
    final segment = segments.elementAtOrNull(position) ?? '';
    if (reached && matcher(segment)) {
      next[position + 1] = true;
    }
  }

  return next;
}

/// The normalized form of a relative path, or null when it climbs above the
/// root.
///
/// The empty and `.` components drop, and `..` resolves against the parent.
String? _normalizeRelative(String path) {
  if (path.isEmpty) {
    return path;
  }
  final parts = <String>[];
  for (final part in path.split('/')) {
    if (part.isEmpty || part == '.') {
      continue;
    }
    if (part == '..') {
      if (parts.isEmpty) {
        return null;
      }
      parts.removeLast();
      continue;
    }
    parts.add(part);
  }

  return parts.join('/');
}

/// The path of the child [name] below the directory [dir].
String _join(String dir, String name) =>
    dir.isEmpty || dir.endsWith('/') ? '$dir$name' : '$dir/$name';

/// The path without its trailing separators.
String _trimTrailingSlashes(String path) {
  var end = path.length;
  while (end > 0 && path.codeUnitAt(end - 1) == _slash) {
    end -= 1;
  }

  return path.substring(0, end);
}

/// The path of a state, which keeps a trailing separator.
String _statePath(String normalized, String trimmed, String path) {
  final dir = trimmed.isNotEmpty && trimmed.length < path.length;
  if (!dir || normalized.isEmpty) {
    return normalized;
  }

  return '$normalized/';
}

/// Whether the part is one the selector never matches against names.
bool _isSpecial(String part) => part.isEmpty || part == '.' || part == '..';

/// Whether the part holds a wildcard character, as `glob.magic_check` reads it.
bool _hasMagic(String part) =>
    part.contains('*') || part.contains('?') || part.contains('[');

/// Orders two paths as their UTF-8 bytes.
///
/// The pinned reader's ordered map compares the bytes, not the code units.
int _comparePaths(String left, String right) {
  final leftBytes = utf8.encode(left);
  final rightBytes = utf8.encode(right);
  final shared = leftBytes.length < rightBytes.length
      ? leftBytes.length
      : rightBytes.length;
  for (var index = 0; index < shared; index++) {
    final leftByte = leftBytes.elementAtOrNull(index);
    final rightByte = rightBytes.elementAtOrNull(index);
    if (leftByte != rightByte) {
      return (leftByte ?? 0) - (rightByte ?? 0);
    }
  }

  return leftBytes.length - rightBytes.length;
}

/// Orders two children by their names.
int _compareChildren(_ScanChild left, _ScanChild right) =>
    _comparePaths(left.name, right.name);

/// The failure of a pattern that is too long, or null.
///
/// Every part gets its separator, an empty one included, so the component
/// count seen is the pattern's own: an emptied part must not smuggle a long
/// tail past the limit and into the selector. A `/` inside a part splits it
/// the same way, so no piece of what the selector compiles escapes the name
/// limit.
MountFailure? _patternFailure(List<String> parts) {
  const components = 65;
  const nameBytes = 256;
  final segments = <String>[];
  for (final part in parts) {
    for (final segment in part.split('/')) {
      if (segments.length >= components) {
        break;
      }
      segments.add(_truncateBytes(segment, nameBytes));
    }
    if (segments.length >= components) {
      break;
    }
  }

  return _tooLongFailure(segments.join('/'));
}

/// The first [bytes] bytes of [text], rounded up to a character boundary.
///
/// The rounding keeps an over-long segment over-long, so the length limit
/// still refuses it.
String _truncateBytes(String text, int bytes) {
  var used = 0;
  final runes = <int>[];
  for (final rune in text.runes) {
    runes.add(rune);
    used += _runeBytes(rune);
    if (used >= bytes) {
      break;
    }
  }

  return String.fromCharCodes(runes);
}

/// The bytes one character takes when it is encoded as UTF-8.
int _runeBytes(int rune) {
  if (rune < 0x80) {
    return 1;
  }
  if (rune < 0x800) {
    return 2;
  }
  if (rune < 0x10000) {
    return 3;
  }

  return 4;
}

/// The failure of a scan that examined more entries than it may.
const MountFailure _scanLimitFailure = MountFailure(
  excType: 'RuntimeError',
  message: 'directory scan examined more than $_maxScanVisits entries',
);

/// The `*` of a pattern.
const int _star = 0x2a;

/// The `?` of a pattern.
const int _question = 0x3f;

/// The `[` of a pattern.
const int _bracket = 0x5b;

/// The `]` of a pattern.
const int _bracketEnd = 0x5d;

/// The `!` that negates a class.
const int _bang = 0x21;

/// The `-` that spans a range of a class.
const int _dash = 0x2d;

/// The separator of a path.
const int _slash = 0x2f;
