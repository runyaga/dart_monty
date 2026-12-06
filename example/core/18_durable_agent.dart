// Examples print what they show. The number in the name is the reading order.
// ignore_for_file: avoid_print, file_names
//
// 18: a durable agent loop
//
// A typed agent script parks on a simulated human approval and survives its
// host process exiting. Tool effects here are journal rows, and the launcher
// records a fixed approval between child processes. A later process rebuilds
// the modules and restores the suspension. Callbacks replay recorded
// outcomes for repeated operation IDs. Enrich and publish run for the first
// time after the restore. The launcher keeps no pool of its own and prints
// one PASS line per property it verified.
//
// Covers: ExternalModule stubs under typeCheck, coroutine-marked host
//         functions, feedStart drive loops over FunctionSnapshot and
//         FutureSnapshot, FunctionSnapshot.dump and loadSnapshot across a
//         process restart, ResourceLimits ceilings a dump keeps.
//
// Docs: https://runyaga.github.io/dart_monty/api/suspend-and-resume.html#persist-a-workflow-across-process-restarts
// Run: dart run example/core/18_durable_agent.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_monty/dart_monty.dart';

// ── The fixed scripts, stubs and operation specifications ────────────────────

// asyncio is supplied by the interpreter. tools and human are host modules
// registered by _openSession, not Python files on disk.
// Monty feeds accept top-level await. The final Python expression becomes
// MontyComplete.output. Here it is the report string, not printed stdout.
const _agentSource = '''
import asyncio
import tools
import human

hits = await asyncio.gather(
    tools.search("search:a", "alpha"),
    tools.search("search:b", "beta"),
)

decision = human.approve("approve:1", "|".join(hits))
repeated = await tools.search("search:a", "alpha")

try:
    detail = tools.enrich("enrich:1")
except ValueError as error:
    detail = "fallback:" + str(error)

draft = "|".join([
    hits[0],
    hits[1],
    decision,
    repeated,
    detail,
])
receipt = tools.publish("publish:1", draft)
draft + "|" + receipt
''';

const _toolsStubs = '''
async def search(operation_id: str, query: str) -> str: ...
def enrich(operation_id: str) -> str: ...
def publish(operation_id: str, report: str) -> str: ...
''';

const _humanStubs = '''
def approve(operation_id: str, summary: str) -> str: ...
''';

const _probeSource = 'tools.publish("publish:probe", 3)';

const _expectedDraft =
    'alpha-hit|beta-hit|approved|alpha-hit|fallback:catalog offline';

const _expectedReport = '$_expectedDraft|published';

const _approvalArgs = ['approve:1', 'alpha-hit|beta-hit'];

const _depthSource = '''
def depth(n: int) -> int:
    if n == 0:
        return 0
    return 1 + depth(n - 1)

depth(requested_depth)
''';

/// One fixed operation specification, as a record value.
typedef _OpSpec = ({
  String id,
  String function,
  List<String> args,
  Map<String, Object?> outcome,
});

const List<_OpSpec> _opSpecs = [
  (
    id: 'search:a',
    function: 'tools.search',
    args: ['search:a', 'alpha'],
    outcome: {'kind': 'value', 'value': 'alpha-hit'},
  ),
  (
    id: 'search:b',
    function: 'tools.search',
    args: ['search:b', 'beta'],
    outcome: {'kind': 'value', 'value': 'beta-hit'},
  ),
  (
    id: 'approve:1',
    function: 'human.approve',
    args: ['approve:1', 'alpha-hit|beta-hit'],
    outcome: {'kind': 'value', 'value': 'approved'},
  ),
  (
    id: 'enrich:1',
    function: 'tools.enrich',
    args: ['enrich:1'],
    outcome: {
      'kind': 'exception',
      'excType': 'ValueError',
      'message': 'catalog offline',
    },
  ),
  (
    id: 'publish:1',
    function: 'tools.publish',
    args: ['publish:1', _expectedDraft],
    outcome: {'kind': 'value', 'value': 'published'},
  ),
];

// ── Shapes shared across the phases, as record types ─────────────────────────

/// The rebuilt modules, the callbacks wired into them, and their counters.
typedef _AgentState = ({
  _Journal journal,
  Map<String, int> invocations,
  ExternalModule tools,
  ExternalModule human,
  ExternalFunction search,
});

/// Everything the launcher gathers before it starts checking.
typedef _Evidence = ({
  Map<String, Object?> baseline,
  Map<String, Object?> park,
  Map<String, Object?> resume,
  Map<String, Object?> checkpoint,
  int parkExitCode,
  bool parkedOnlySearches,
  String offlineAnswer,
  int snapshotBytes,
  _Journal baselineJournal,
  _Journal restartJournal,
});

// ── Entry point: the launcher, or one of the three child phases ──────────────

Future<void> main(List<String> arguments) async {
  try {
    switch (arguments) {
      case []:
        if (!await _launch()) {
          exitCode = 1;
        }
      case ['--baseline', final directory]:
        await _runChild('baseline', directory, _runBaseline);
      case ['--park', final directory]:
        await _runChild('park', directory, _runPark);
      case ['--resume', final directory]:
        await _runChild('resume', directory, _runResume);
      default:
        throw ArgumentError.value(arguments, 'arguments', 'unknown phase');
    }
  } on _CheckFailure catch (failure) {
    stderr.writeln('durable agent: $failure');
    exitCode = 1;
  }
}

/// Runs one child phase and writes its version-1 result file.
Future<void> _runChild(
  String kind,
  String directory,
  Future<Map<String, Object?>> Function(String) run,
) async {
  final result = await run(directory);
  await _writeJson(File(_path(directory, '$kind-result.json')), result);
}

// ── The launcher: children, offline approval, checks, PASS lines ─────────────

Future<bool> _launch() async {
  final root = await Directory.systemTemp.createTemp('durable_agent_');
  var ok = true;
  try {
    _verify(await _gatherEvidence(root));
  } on _CheckFailure catch (failure) {
    stderr.writeln('durable agent: $failure');
    ok = false;
  } finally {
    ok = await _deleteRoot(root) && ok;
  }
  if (ok) {
    _printPassLines();
  }

  return ok;
}

/// Runs the three children in order, records the offline approval between
/// park and resume, and loads every artefact the checks read.
Future<_Evidence> _gatherEvidence(Directory root) async {
  final baselineDir = Directory(_path(root.path, 'baseline'));
  final restartDir = Directory(_path(root.path, 'restart'));
  await baselineDir.create();
  await restartDir.create();
  final baselineJournal = File(_path(baselineDir.path, 'journal.json'));
  final restartJournal = File(_path(restartDir.path, 'journal.json'));
  final baseline = await _childRun(
    ['--baseline', baselineDir.path],
    'baseline',
    _path(baselineDir.path, 'baseline-result.json'),
  );
  final park = await _childRun(
    ['--park', restartDir.path],
    'park',
    _path(restartDir.path, 'park-result.json'),
  );
  final offline = await _approveOffline(restartJournal);
  final resume = await _childRun(
    ['--resume', restartDir.path],
    'resume',
    _path(restartDir.path, 'resume-result.json'),
  );
  final checkpoint = _objectAt(
    jsonDecode(
      await File(_path(restartDir.path, 'checkpoint.json')).readAsString(),
    ),
    'checkpoint',
  );

  return (
    baseline: baseline.result,
    park: park.result,
    resume: resume.result,
    checkpoint: checkpoint,
    parkExitCode: park.exitCode,
    parkedOnlySearches: offline.onlySearches,
    offlineAnswer: offline.answer,
    snapshotBytes: await File(_path(restartDir.path, 'snapshot.bin')).length(),
    baselineJournal: await _Journal.open(baselineJournal),
    restartJournal: await _Journal.open(restartJournal),
  );
}

/// Spawns this script as one child phase and loads its result file. A child
/// must exit 0 and write no stdout. Its stderr belongs to the diagnostics.
Future<({int exitCode, Map<String, Object?> result})> _childRun(
  List<String> arguments,
  String kind,
  String resultPath,
) async {
  final run = await Process.run(Platform.resolvedExecutable, [
    Platform.script.toFilePath(),
    ...arguments,
  ]);
  final hasStdout = switch (run.stdout) {
    final String text => text.isNotEmpty,
    _ => true,
  };
  if (run.exitCode != 0 || hasStdout) {
    _reportChildFailure(kind, run.exitCode, run.stdout, run.stderr);
  }
  final file = File(resultPath);
  if (!file.existsSync()) {
    throw _CheckFailure('$kind wrote no result file');
  }
  final result = _objectAt(
    jsonDecode(await file.readAsString()),
    '$kind result',
  );
  if (_intAt(result['version'], '$kind result version') != 1) {
    throw _CheckFailure('$kind result is not version 1');
  }

  return (exitCode: run.exitCode, result: result);
}

void _reportChildFailure(
  String kind,
  int exitCode,
  Object? outText,
  Object? errText,
) {
  stderr.writeln('durable agent: $kind child failed with exit code $exitCode');
  if (outText is String && outText.isNotEmpty) {
    stderr
      ..writeln('--- $kind stdout ---')
      ..write(outText);
  }
  if (errText is String && errText.isNotEmpty) {
    stderr
      ..writeln('--- $kind stderr ---')
      ..write(errText);
  }
  throw _CheckFailure('$kind child failed');
}

/// With the park child gone and no launcher pool, answers the parked
/// approval from the journal: the demonstration's offline approval.
Future<({bool onlySearches, String answer})> _approveOffline(
  File journalFile,
) async {
  final journal = await _Journal.open(journalFile);
  final onlySearches = _setsEqual(
    journal.operations.keys.toSet(),
    const {'search:a', 'search:b'},
  );
  final answer = await journal.execute(
    'approve:1',
    'human.approve',
    _approvalArgs,
  );

  return (
    onlySearches: onlySearches,
    answer: _stringValue(answer, 'the offline approval answer'),
  );
}

Future<bool> _deleteRoot(Directory root) async {
  try {
    await root.delete(recursive: true);

    return true;
  } on FileSystemException catch (error) {
    stderr.writeln('durable agent: could not delete ${root.path}: $error');

    return false;
  }
}

void _printPassLines() {
  const names = [
    'module-stubs',
    'search-fanout',
    'parked-at-approval',
    'worker-released',
    'host-restarted',
    'worker-restarted',
    'restored-approval',
    'journal-replay',
    'effects-once',
    'restored-tool-error',
    'report-matches',
    'dump-limit-retained',
    'loose-limit-control',
  ];
  for (final name in names) {
    print('PASS $name');
  }
  print('DEMO OK durable_agent');
}

// ── The thirteen checks, in the order their PASS lines print ─────────────────

void _verify(_Evidence evidence) {
  _checkModuleStubs(evidence);
  _checkSearchFanout(evidence);
  _checkParkedAtApproval(evidence);
  _checkWorkerReleased(evidence);
  _checkHostRestarted(evidence);
  _checkWorkerRestarted(evidence);
  _checkRestoredApproval(evidence);
  _checkJournalReplay(evidence);
  _checkEffectsOnce(evidence);
  _checkRestoredToolError(evidence);
  _checkReportMatches(evidence);
  _checkDumpLimitRetained(evidence);
  _checkLooseLimitControl(evidence);
}

void _checkModuleStubs(_Evidence evidence) {
  for (final result in [evidence.baseline, evidence.park, evidence.resume]) {
    if (result['toolsStubsExact'] != true) {
      throw _CheckFailure('the tools stubs differ in ${result['kind']}');
    }
    if (result['humanStubsExact'] != true) {
      throw _CheckFailure('the human stubs differ in ${result['kind']}');
    }
  }
  for (final result in [evidence.baseline, evidence.park]) {
    if (_resultInt(result, 'imports') <= 0) {
      throw _CheckFailure('${result['kind']} saw no import');
    }
    if (_resultInt(result, 'importStubs') <= 0) {
      throw _CheckFailure('${result['kind']} saw no import_stubs');
    }
  }
  if (evidence.resume['probeRejected'] != true) {
    throw const _CheckFailure(
      'the restored session accepted the mistyped publish',
    );
  }
  if (_intAt(
        _invocations(evidence.resume)['publish:1'],
        'resume publish:1',
      ) !=
      1) {
    throw const _CheckFailure(
      'the mistyped probe reached the publish callback',
    );
  }
}

void _checkSearchFanout(_Evidence evidence) {
  if (!_listsEqual(
    _intsAt(evidence.baseline['batchWidths'], 'baseline batch widths'),
    const [2, 1],
  )) {
    throw const _CheckFailure('the baseline batch widths differ');
  }
  if (!_listsEqual(
    _intsAt(evidence.park['batchWidths'], 'park batch widths'),
    const [2],
  )) {
    throw const _CheckFailure('the park batch widths differ');
  }
  if (!_listsEqual(
    _intsAt(evidence.resume['batchWidths'], 'resume batch widths'),
    const [1],
  )) {
    throw const _CheckFailure('the resume batch widths differ');
  }
  for (final result in [evidence.baseline, evidence.park, evidence.resume]) {
    if (_resultInt(result, 'setChecks') !=
        _intsAt(result['batchWidths'], 'batch widths').length) {
      throw _CheckFailure(
        '${result['kind']} did not compare pending ids as sets',
      );
    }
  }
}

void _checkParkedAtApproval(_Evidence evidence) {
  final checkpoint = evidence.checkpoint;
  if (_intAt(checkpoint['version'], 'checkpoint version') != 1) {
    throw const _CheckFailure('the checkpoint version differs');
  }
  if (_stringAt(checkpoint['functionName'], 'checkpoint functionName') !=
      'human.approve') {
    throw const _CheckFailure('the checkpoint is not the approval call');
  }
  if (!_listsEqual(
    _stringsAt(checkpoint['args'], 'checkpoint args'),
    _approvalArgs,
  )) {
    throw const _CheckFailure('the checkpointed approval args differ');
  }
  if (_objectAt(checkpoint['kwargs'], 'checkpoint kwargs').isNotEmpty) {
    throw const _CheckFailure('the checkpoint kwargs are not empty');
  }
  if (_intAt(
        checkpoint['pendingSearchCount'],
        'checkpoint pendingSearchCount',
      ) !=
      0) {
    throw const _CheckFailure('the checkpoint has pending searches');
  }
  if (!_listsEqual(
    _intsAt(checkpoint['batchWidths'], 'checkpoint batch widths'),
    const [2],
  )) {
    throw const _CheckFailure('the checkpoint batch widths differ');
  }
  if (evidence.snapshotBytes <= 0) {
    throw const _CheckFailure('the parked snapshot dump is empty');
  }
  if (!evidence.parkedOnlySearches) {
    throw const _CheckFailure(
      'the parked journal held more than the two searches',
    );
  }
}

void _checkWorkerReleased(_Evidence evidence) {
  if (evidence.parkExitCode != 0) {
    throw _CheckFailure('the park child exited with ${evidence.parkExitCode}');
  }
  if (_resultInt(evidence.park, 'workerPid') <= 0) {
    throw const _CheckFailure('the parked worker pid is not positive');
  }
  if (!evidence.park.containsKey('closedWorkerPid') ||
      evidence.park['closedWorkerPid'] != null) {
    throw const _CheckFailure('the closed worker pid was not recorded as null');
  }
}

void _checkHostRestarted(_Evidence evidence) {
  final parkPid = _resultInt(evidence.park, 'hostPid');
  final resumePid = _resultInt(evidence.resume, 'hostPid');
  if (parkPid <= 0 || resumePid <= 0) {
    throw const _CheckFailure('a child recorded no Dart process id');
  }
  if (parkPid == resumePid) {
    throw const _CheckFailure('park and resume shared one Dart process');
  }
}

void _checkWorkerRestarted(_Evidence evidence) {
  final parkPid = _resultInt(evidence.park, 'workerPid');
  final resumePid = _resultInt(evidence.resume, 'workerPid');
  if (parkPid <= 0 || resumePid <= 0) {
    throw const _CheckFailure('a child recorded no worker pid');
  }
  if (parkPid == resumePid) {
    throw const _CheckFailure('park and resume shared one worker');
  }
}

void _checkRestoredApproval(_Evidence evidence) {
  final restored = _objectAt(
    evidence.resume['restored'],
    'the restored snapshot',
  );
  final checkpoint = evidence.checkpoint;
  final name = _stringAt(restored['functionName'], 'restored functionName');
  if (name != 'human.approve') {
    throw _CheckFailure('the restored call is $name');
  }
  if (name !=
      _stringAt(checkpoint['functionName'], 'checkpoint functionName')) {
    throw const _CheckFailure(
      'the restored call name differs from the checkpoint',
    );
  }
  if (_intAt(restored['callId'], 'restored callId') !=
      _intAt(checkpoint['callId'], 'checkpoint callId')) {
    throw const _CheckFailure(
      'the restored call id differs from the checkpoint',
    );
  }
  if (!_listsEqual(
    _stringsAt(restored['args'], 'restored args'),
    _stringsAt(checkpoint['args'], 'checkpoint args'),
  )) {
    throw const _CheckFailure(
      'the restored approval args differ from the checkpoint',
    );
  }
  if (_objectAt(restored['kwargs'], 'restored kwargs').isNotEmpty ||
      _objectAt(checkpoint['kwargs'], 'checkpoint kwargs').isNotEmpty) {
    throw const _CheckFailure('the approval carried keyword arguments');
  }
  if (_resultInt(evidence.resume, 'approvalRequestsAtRestore') != 1) {
    throw const _CheckFailure(
      'approve:1 was not requested exactly once before the restore',
    );
  }
  if (_intAt(
        _invocations(evidence.resume)['approve:1'],
        'resume approve:1',
      ) !=
      1) {
    throw const _CheckFailure(
      'the rebuilt approve callback did not run exactly once',
    );
  }
  if (evidence.offlineAnswer != 'approved') {
    throw _CheckFailure(
      'the offline approval answered ${evidence.offlineAnswer}',
    );
  }
}

void _checkJournalReplay(_Evidence evidence) {
  final requests = evidence.baselineJournal.counts('requests');
  final replays = evidence.baselineJournal.counts('replays');
  if (_intAt(requests['search:a'], 'baseline requests search:a') != 2) {
    throw const _CheckFailure('baseline search:a requests differ');
  }
  if (_intAt(replays['search:a'], 'baseline replays search:a') != 1) {
    throw const _CheckFailure('baseline search:a replays differ');
  }
  for (final opId in const ['search:b', 'approve:1', 'enrich:1', 'publish:1']) {
    if (_intAt(requests[opId], 'baseline requests $opId') != 1) {
      throw _CheckFailure('baseline $opId requests differ');
    }
    if (_intAt(replays[opId], 'baseline replays $opId') != 0) {
      throw _CheckFailure('baseline $opId replays differ');
    }
  }
  final restartRequests = evidence.restartJournal.counts('requests');
  final restartReplays = evidence.restartJournal.counts('replays');
  if (_intAt(restartRequests['search:a'], 'restart requests search:a') != 2) {
    throw const _CheckFailure('restart search:a requests differ');
  }
  if (_intAt(restartReplays['search:a'], 'restart replays search:a') != 1) {
    throw const _CheckFailure('restart search:a replays differ');
  }
  if (_intAt(restartRequests['approve:1'], 'restart requests approve:1') != 2) {
    throw const _CheckFailure('restart approve:1 requests differ');
  }
  if (_intAt(restartReplays['approve:1'], 'restart replays approve:1') != 1) {
    throw const _CheckFailure('restart approve:1 replays differ');
  }
  for (final opId in const ['search:b', 'enrich:1', 'publish:1']) {
    if (_intAt(restartRequests[opId], 'restart requests $opId') != 1) {
      throw _CheckFailure('restart $opId requests differ');
    }
    if (_intAt(restartReplays[opId], 'restart replays $opId') != 0) {
      throw _CheckFailure('restart $opId replays differ');
    }
  }
}

void _checkEffectsOnce(_Evidence evidence) {
  for (final journal in [evidence.baselineJournal, evidence.restartJournal]) {
    final operations = journal.operations;
    if (operations.length != _opSpecs.length) {
      throw _CheckFailure('a journal holds ${operations.length} operations');
    }
    for (final spec in _opSpecs) {
      if (!_jsonEquals(operations[spec.id], _specRecord(spec))) {
        throw _CheckFailure(
          'operation ${spec.id} differs from its specification',
        );
      }
    }
    final effects = journal.effects;
    if (effects.length != _opSpecs.length) {
      throw _CheckFailure('a journal holds ${effects.length} effect rows');
    }
  }
}

void _checkRestoredToolError(_Evidence evidence) {
  final invocations = _invocations(evidence.resume);
  if (_intAt(invocations['enrich:1'], 'resume enrich:1') != 1 ||
      _intAt(invocations['publish:1'], 'resume publish:1') != 1) {
    throw const _CheckFailure(
      'the rebuilt enrich and publish callbacks did not each run once',
    );
  }
  final outcome = _objectAt(
    _objectAt(
      evidence.restartJournal.operations['enrich:1'],
      'operation enrich:1',
    )['outcome'],
    'the enrich outcome',
  );
  if (_stringAt(outcome['kind'], 'enrich outcome kind') != 'exception') {
    throw const _CheckFailure('the enrich outcome is not an exception');
  }
  if (_stringAt(outcome['excType'], 'enrich excType') != 'ValueError') {
    throw const _CheckFailure('the enrich exception type differs');
  }
  if (_stringAt(outcome['message'], 'enrich message') != 'catalog offline') {
    throw const _CheckFailure('the enrich message differs');
  }
  if (!_stringAt(
    evidence.resume['report'],
    'resume report',
  ).contains('fallback:catalog offline')) {
    throw const _CheckFailure('the resumed report lacks the fallback');
  }
}

void _checkReportMatches(_Evidence evidence) {
  if (_stringAt(evidence.baseline['report'], 'baseline report') !=
      _expectedReport) {
    throw const _CheckFailure('the baseline report differs');
  }
  if (_stringAt(evidence.resume['report'], 'resume report') !=
      _expectedReport) {
    throw const _CheckFailure('the resumed report differs');
  }
}

void _checkDumpLimitRetained(_Evidence evidence) {
  if (evidence.resume['depth100Rejected'] != true) {
    throw const _CheckFailure(
      'depth(100) did not raise in the restored session',
    );
  }
  if (_resultInt(evidence.resume, 'depth40') != 40) {
    throw const _CheckFailure('depth(40) did not return 40');
  }
}

void _checkLooseLimitControl(_Evidence evidence) {
  if (_resultInt(evidence.resume, 'freshDepth100') != 100) {
    throw const _CheckFailure(
      'a fresh destination session did not return depth(100)',
    );
  }
}

// ── The sessions and pools every child uses ──────────────────────────────────

const _sourceLimits = ResourceLimits(
  maxRecursionDepth: 50,
  maxSuspensions: 100,
);

const _destinationLimits = ResourceLimits(
  maxRecursionDepth: 500,
  maxSuspensions: 1000,
);

Future<T> _withAgentPool<T>(FutureOr<T> Function(Monty monty) body) =>
    Monty.withPool(
      body,
      maxProcesses: 1,
      requestTimeout: const Duration(seconds: 30),
    );

Future<T> _withAgentSession<T>(
  Monty monty,
  _AgentState agent,
  FutureOr<T> Function(MontySession session) body, {
  required bool destination,
}) => monty.withSession(
  body,
  externalModules: {
    'tools': .module(agent.tools),
    'human': .module(agent.human),
  },
  limits: destination ? _destinationLimits : _sourceLimits,
  typeCheck: true,
  typeCheckStubs: 'requested_depth: int',
);

/// The park child closes its session by hand: it reads the worker pid again
/// once the session is closed.
Future<MontySession> _openSession(
  Monty monty,
  _AgentState agent, {
  required bool destination,
}) => monty.checkout(
  externalModules: {
    'tools': .module(agent.tools),
    'human': .module(agent.human),
  },
  limits: destination ? _destinationLimits : _sourceLimits,
  typeCheck: true,
  typeCheckStubs: 'requested_depth: int',
);

// ── The baseline child: an uninterrupted run ─────────────────────────────────

Future<Map<String, Object?>> _runBaseline(String directory) async {
  final journal = await _Journal.create(File(_path(directory, 'journal.json')));
  final agent = _buildAgent(journal);

  return _withAgentPool(
    (monty) => _withAgentSession(monty, agent, destination: false, (
      session,
    ) async {
      final driver = _Driver(agent.search);
      final done = await driver.drive(await session.feedStart(_agentSource));
      final workerPid = _positiveWorkerPid(session.workerPid, 'baseline');

      return {
        'version': 1,
        'kind': 'baseline',
        ..._stubChecks(agent),
        'imports': driver.count(_DriverCounter.imports),
        'importStubs': driver.count(_DriverCounter.importStubs),
        'invocations': Map.of(agent.invocations),
        'batchWidths': [...driver.batchWidths],
        'setChecks': driver.count(_DriverCounter.setChecks),
        'hostPid': pid,
        'workerPid': workerPid,
        'report': _reportText(done),
      };
    }),
  );
}

// ── The park child: stop at the approval, dump, release the worker ───────────

Future<Map<String, Object?>> _runPark(String directory) async {
  final journal = await _Journal.create(File(_path(directory, 'journal.json')));
  final agent = _buildAgent(journal);

  return _withAgentPool((monty) async {
    final session = await _openSession(monty, agent, destination: false);
    final Map<String, Object?> result;
    try {
      final driver = _Driver(agent.search);
      final parked = await driver.drive(
        await session.feedStart(_agentSource),
        stopAtApproval: true,
      );
      final approval = _approvalSnapshot(parked);
      final dump = await approval.dump();
      if (dump.isEmpty) {
        throw const _CheckFailure('the parked dump is empty');
      }
      await _writeBytes(File(_path(directory, 'snapshot.bin')), dump);
      final workerPid = _positiveWorkerPid(session.workerPid, 'parked');
      await _writeJson(
        File(_path(directory, 'checkpoint.json')),
        _checkpoint(approval, workerPid, driver),
      );
      result = {
        'version': 1,
        'kind': 'park',
        ..._stubChecks(agent),
        'imports': driver.count(_DriverCounter.imports),
        'importStubs': driver.count(_DriverCounter.importStubs),
        'invocations': Map.of(agent.invocations),
        'batchWidths': [...driver.batchWidths],
        'setChecks': driver.count(_DriverCounter.setChecks),
        'hostPid': pid,
        'workerPid': workerPid,
      };
    } finally {
      await session.close();
    }
    result['closedWorkerPid'] = session.workerPid;

    return result;
  });
}

FunctionSnapshot _approvalSnapshot(MontySnapshot parked) {
  if (parked case final FunctionSnapshot approval) {
    if (approval.functionName != 'human.approve') {
      throw _CheckFailure('parked on ${approval.functionName}');
    }

    return approval;
  }
  throw const _CheckFailure('the feed did not park on the approval call');
}

Map<String, Object?> _checkpoint(
  FunctionSnapshot approval,
  int workerPid,
  _Driver driver,
) => {
  'version': 1,
  'functionName': approval.functionName,
  'args': [
    for (final arg in approval.args) _stringValue(arg, 'approval argument'),
  ],
  'kwargs': <String, Object?>{},
  'callId': approval.callId,
  'hostPid': pid,
  'workerPid': workerPid,
  'pendingSearchCount': 0,
  'batchWidths': [...driver.batchWidths],
};

// ── The resume child: load the dump, finish, prove the limits ────────────────

Future<Map<String, Object?>> _runResume(String directory) async {
  final journal = await _Journal.open(File(_path(directory, 'journal.json')));
  final approvalRequests = _intAt(
    journal.counts('requests')['approve:1'],
    'requests approve:1',
  );
  if (approvalRequests != 1) {
    throw _CheckFailure(
      'approve:1 was requested $approvalRequests times before the restore',
    );
  }
  final agent = _buildAgent(journal);

  return _withAgentPool((monty) async {
    final result = await _restoredRun(
      monty,
      agent,
      directory,
      approvalRequests,
    );
    result['freshDepth100'] = await _freshDepth100(monty, agent);

    return result;
  });
}

/// The restored session's own run: load the dump, finish the agent, prove
/// the dump's ceiling and the typed rejection.
Future<Map<String, Object?>> _restoredRun(
  Monty monty,
  _AgentState agent,
  String directory,
  int approvalRequests,
) => _withAgentSession(monty, agent, destination: true, (session) async {
  final restored = await _loadParkedApproval(session, directory);
  final workerPid = _positiveWorkerPid(session.workerPid, 'restored');
  final driver = _Driver(agent.search);
  final done = await driver.drive(restored.approval);
  // These are later feeds in the restored session. They keep the dump's
  // recursion limit, so depth(100) fails and depth(40) returns 40. The
  // expected typing and runtime errors leave the session usable. A fresh
  // destination without the dump returns 100 for depth(100).
  final probeRejected = await _probeRejected(session, agent);
  final depth100Rejected = await _depth100Rejected(session, agent);
  final depth40 = await _depthResult(session, agent, 40);

  return {
    'version': 1,
    'kind': 'resume',
    ..._stubChecks(agent),
    'imports': driver.count(_DriverCounter.imports),
    'importStubs': driver.count(_DriverCounter.importStubs),
    'invocations': Map.of(agent.invocations),
    'batchWidths': [...driver.batchWidths],
    'setChecks': driver.count(_DriverCounter.setChecks),
    'hostPid': pid,
    'workerPid': workerPid,
    'report': _reportText(done),
    'approvalRequestsAtRestore': approvalRequests,
    'restored': restored.metadata,
    'probeRejected': probeRejected,
    'depth100Rejected': depth100Rejected,
    'depth40': depth40,
  };
});

/// A fresh destination session, without a restore, keeps the loose limit.
Future<int> _freshDepth100(Monty monty, _AgentState agent) => _withAgentSession(
  monty,
  agent,
  destination: true,
  (fresh) => _depthResult(fresh, agent, 100),
);

/// Loads snapshot.bin into a fresh destination session and checks it
/// against checkpoint.json. _openSession registers newly built tools and
/// human modules before the load. The dump restores the Python imports,
/// variables and pending approval, and host callbacks come from those new
/// registrations. The imported tools binding stays available to later feeds.
Future<({FunctionSnapshot approval, Map<String, Object?> metadata})>
_loadParkedApproval(MontySession session, String directory) async {
  final dumpFile = File(_path(directory, 'snapshot.bin'));
  if (!dumpFile.existsSync()) {
    throw const _CheckFailure('snapshot.bin is missing');
  }
  final dump = await dumpFile.readAsBytes();
  if (dump.isEmpty) {
    throw const _CheckFailure('snapshot.bin is empty');
  }
  final snapshot = await session.loadSnapshot(dump);
  if (snapshot case final FunctionSnapshot approval) {
    final checkpoint = _objectAt(
      jsonDecode(
        await File(_path(directory, 'checkpoint.json')).readAsString(),
      ),
      'checkpoint',
    );
    final args = _checkpointedArgs(approval, checkpoint);

    return (
      approval: approval,
      metadata: {
        'functionName': approval.functionName,
        'args': args,
        'kwargs': <String, Object?>{},
        'callId': approval.callId,
      },
    );
  }
  throw const _CheckFailure('the restored snapshot is not a function call');
}

/// The approval's string arguments, after checking the restored call
/// against the checkpoint: same name, call id, args and empty kwargs.
List<String> _checkpointedArgs(
  FunctionSnapshot approval,
  Map<String, Object?> checkpoint,
) {
  final savedName = _stringAt(
    checkpoint['functionName'],
    'checkpoint functionName',
  );
  if (approval.functionName != 'human.approve') {
    throw _CheckFailure('the restored call is ${approval.functionName}');
  }
  if (approval.functionName != savedName) {
    throw const _CheckFailure(
      'the restored call name differs from the checkpoint',
    );
  }
  if (approval.callId != _intAt(checkpoint['callId'], 'checkpoint callId')) {
    throw const _CheckFailure(
      'the restored call id differs from the checkpoint',
    );
  }
  final args = [
    for (final arg in approval.args) _stringValue(arg, 'approval argument'),
  ];
  if (!_listsEqual(args, _stringsAt(checkpoint['args'], 'checkpoint args'))) {
    throw const _CheckFailure('the restored approval args differ');
  }
  if (approval.kwargs.isNotEmpty) {
    throw const _CheckFailure(
      'the restored approval carried keyword arguments',
    );
  }

  return args;
}

/// The mistyped publish is rejected by the restored session's type check,
/// before any callback runs.
Future<bool> _probeRejected(MontySession session, _AgentState agent) async {
  final before = Map.of(agent.invocations);
  await _requireTypingError(session, _probeSource, 'the mistyped publish');
  final extra = <String>[
    for (final entry in agent.invocations.entries)
      if ((before[entry.key] ?? 0) != entry.value) entry.key,
  ];
  if (extra.isNotEmpty) {
    throw _CheckFailure('the probe reached tools: ${extra.join(', ')}');
  }

  return true;
}

/// Requires that the type check rejects [code], and fails when it runs.
Future<void> _requireTypingError(
  MontySession session,
  String code,
  String what,
) async {
  try {
    await session.feedStart(code);
  } on MontyTypingError {
    return;
  }
  throw _CheckFailure('the restored session accepted $what');
}

/// depth(100) still hits the dump's recursion ceiling of 50.
Future<bool> _depth100Rejected(MontySession session, _AgentState agent) async {
  try {
    await _depthResult(session, agent, 100);
  } on MontyRuntimeError catch (error) {
    final excType = error.exception.excType;
    if (excType != 'RecursionError') {
      throw _CheckFailure('depth(100) raised $excType');
    }

    return true;
  }
  throw const _CheckFailure('depth(100) completed in the restored session');
}

Future<int> _depthResult(
  MontySession session,
  _AgentState agent,
  int depth,
) async {
  final driver = _Driver(agent.search);
  final done = await driver.drive(
    await session.feedStart(
      _depthSource,
      inputs: {'requested_depth': MontyInt(depth)},
    ),
  );

  return _intValue(_outputOf(done), 'depth($depth)');
}

// ── The agent: rebuilt modules with journaling callbacks ─────────────────────

/// A host callback, as the sandbox calls it.
typedef _HostCallback =
    FutureOr<MontyValue> Function(List<MontyValue>, Map<String, MontyValue>);

/// One journaling callback for [function]: it validates the call, records
/// the invocation, and answers from the journal.
_HostCallback _journalCallback(
  _Journal journal,
  Map<String, int> invocations,
  String function,
) => (args, kwargs) {
  if (kwargs.isNotEmpty) {
    throw ExternalException(
      PythonException.typeError,
      '$function does not accept keyword arguments',
    );
  }
  final values = [
    for (final arg in args)
      switch (arg) {
        MontyString(:final value) => value,
        _ => throw ExternalException(
          PythonException.typeError,
          '$function arguments must be strings',
        ),
      },
  ];
  if (values case [final opId, ...]) {
    _bump(invocations, opId);

    return journal.execute(opId, function, values);
  }
  throw ExternalException(
    PythonException.typeError,
    '$function requires an operation id',
  );
};

_AgentState _buildAgent(_Journal journal) {
  final invocations = <String, int>{};
  _HostCallback callback(String function) =>
      _journalCallback(journal, invocations, function);
  // coroutine lets asyncio.gather run several search calls concurrently.
  final search = ExternalFunction(
    'search',
    coroutine(callback('tools.search')),
  );
  final enrich = ExternalFunction('enrich', callback('tools.enrich'));
  final publish = ExternalFunction('publish', callback('tools.publish'));
  final approve = ExternalFunction('approve', callback('human.approve'));

  return (
    journal: journal,
    invocations: invocations,
    tools: ExternalModule({
      'search': search,
      'enrich': enrich,
      'publish': publish,
    }, stubs: _toolsStubs),
    human: ExternalModule({'approve': approve}, stubs: _humanStubs),
    search: search,
  );
}

// ── The feedStart drive loop every phase runs ────────────────────────────────

enum _DriverCounter { imports, importStubs, setChecks }

/// One feedStart drive loop: it captures searches and counts what it sees.
final class _Driver {
  _Driver(this.search);

  final ExternalFunction search;
  final captures =
      <int, ({List<MontyValue> args, Map<String, MontyValue> kwargs})>{};
  final counters = <_DriverCounter, int>{};
  final batchWidths = <int>[];

  int count(_DriverCounter key) => counters[key] ?? 0;

  /// Drives [first] to completion, or to the approval when [stopAtApproval].
  Future<MontySnapshot> drive(
    MontySnapshot first, {
    bool stopAtApproval = false,
  }) async {
    var snapshot = first;
    while (snapshot is! MontyComplete) {
      final next = await _driveStep(snapshot, stopAtApproval);
      if (next == null) {
        return snapshot;
      }
      snapshot = next;
    }
    if (captures.isNotEmpty) {
      throw const _CheckFailure('the feed completed with pending searches');
    }

    return snapshot;
  }

  Future<MontySnapshot?> _driveStep(
    MontySnapshot snapshot,
    bool stopAtApproval,
  ) async => switch (snapshot) {
    final FunctionSnapshot call => await _driveCall(call, stopAtApproval),
    final FutureSnapshot futures => await _driveFutures(futures),
    final NameLookupSnapshot lookup => throw _CheckFailure(
      'unexpected name lookup: ${lookup.variableName}',
    ),
    MontyComplete() => snapshot,
  };

  Future<MontySnapshot?> _driveCall(
    FunctionSnapshot call,
    bool stopAtApproval,
  ) {
    if (call.isOsFunction) {
      return _driveOsCall(call);
    }

    // Host-module calls arrive with qualified names, such as tools.search.
    return switch (call.functionName) {
      'tools.search' => _captureSearch(call),
      'human.approve' => _answerApproval(call, stopAtApproval),
      'tools.enrich' => _answerPlainTool(call, 'tools.enrich'),
      'tools.publish' => _answerPlainTool(call, 'tools.publish'),
      _ => throw _CheckFailure(
        'unexpected function snapshot: ${call.functionName}',
      ),
    };
  }

  /// Imports are OS function snapshots. resumeAuto supplies the configured
  /// module values and stubs. Anything else is unexpected.
  Future<MontySnapshot> _driveOsCall(FunctionSnapshot call) {
    final name = call.functionName;
    final counter = switch (name) {
      'import' => _DriverCounter.imports,
      'import_stubs' => _DriverCounter.importStubs,
      _ => throw _CheckFailure('unexpected OS function snapshot: $name'),
    };
    counters.update(counter, (count) => count + 1, ifAbsent: () => 1);

    return call.resumeAuto();
  }

  /// A search becomes a pending future, so asyncio.gather fans out: capture
  /// the call, keyed by its call id, and settle it at the futures snapshot.
  /// ExternalFuture marks the call pending without running its callback.
  /// _driveFutures invokes the captured callbacks and settles their call IDs.
  /// The first gather makes a batch of two. The later search makes a batch of
  /// one.
  Future<MontySnapshot> _captureSearch(FunctionSnapshot call) {
    if (call.kwargs.isNotEmpty) {
      throw const _CheckFailure('tools.search received keyword arguments');
    }
    if (captures.containsKey(call.callId)) {
      throw _CheckFailure('duplicate tools.search call id ${call.callId}');
    }
    captures[call.callId] = (
      args: List.of(call.args),
      kwargs: Map.of(call.kwargs),
    );

    return call.resume(const ExternalFuture());
  }

  // feedStart pauses before invoking this registered host callback. Parking
  // leaves it uncalled. resumeAuto invokes the callback and awaits its answer
  // before Python continues.
  Future<MontySnapshot?> _answerApproval(
    FunctionSnapshot call,
    bool stopAtApproval,
  ) async {
    if (call.isOsFunction) {
      throw const _CheckFailure('the approval arrived as an OS call');
    }
    if (call.kwargs.isNotEmpty) {
      throw const _CheckFailure('human.approve received keyword arguments');
    }
    final args = [
      for (final arg in call.args) _stringValue(arg, 'human.approve argument'),
    ];
    if (!_listsEqual(args, _approvalArgs)) {
      throw _CheckFailure('human.approve args differ: ${jsonEncode(args)}');
    }
    if (captures.isNotEmpty) {
      throw const _CheckFailure('the approval arrived with pending searches');
    }
    if (stopAtApproval) {
      return null;
    }

    return call.resumeAuto();
  }

  // resumeAuto invokes the registered callback. Its ExternalException becomes
  // a Python exception: enrich raises ValueError("catalog offline") and the
  // script catches it to produce "fallback:catalog offline".
  Future<MontySnapshot> _answerPlainTool(FunctionSnapshot call, String name) {
    if (call.kwargs.isNotEmpty) {
      throw _CheckFailure('$name received keyword arguments');
    }

    return call.resumeAuto();
  }

  /// Every task waits on the captured searches: run the rebuilt callbacks
  /// together, then settle each pending future with its value. The pending
  /// ids are compared as sets, never in order.
  Future<MontySnapshot> _driveFutures(FutureSnapshot futures) async {
    final pending = futures.pendingCallIds;
    if (pending.isEmpty) {
      throw const _CheckFailure('a futures snapshot with no pending calls');
    }
    final pendingSet = Set.of(pending);
    if (pendingSet.length != pending.length) {
      throw _CheckFailure('duplicate pending call ids: $pending');
    }
    if (!_setsEqual(pendingSet, captures.keys.toSet())) {
      throw const _CheckFailure(
        'the pending call ids do not match the captured searches',
      );
    }
    batchWidths.add(pending.length);
    counters.update(
      _DriverCounter.setChecks,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
    final values = await Future.wait([
      for (final id in pending) _searchAnswer(id),
    ]);
    final answers = <int, ExternalSettledResult>{
      for (final (index, id) in pending.indexed)
        id: ExternalReturnValue(values[index]),
    };
    captures.clear();

    return futures.resume(answers);
  }

  Future<MontyValue> _searchAnswer(int id) async {
    final call = captures[id];
    if (call == null) {
      throw _CheckFailure('no captured search for call $id');
    }

    return search.fn(call.args, call.kwargs);
  }
}

// ── The journal: version-1 JSON, effects committed with their answers ────────

/// A journal: its file and the decoded version-1 document it holds.
final class _Journal {
  _Journal._(this.file, this._data);

  /// Writes a new, empty journal to [file].
  static Future<_Journal> create(File file) async {
    final journal = _Journal._(file, <String, Object?>{
      'version': 1,
      'operations': <String, Object?>{},
      'effects': <Object?>[],
      'requests': <String, Object?>{},
      'replays': <String, Object?>{},
    }).._validate();
    await journal._commit();

    return journal;
  }

  /// Reads and validates the journal in [file].
  static Future<_Journal> open(File file) async {
    if (!file.existsSync()) {
      throw _CheckFailure('the journal ${file.path} is missing');
    }
    final journal = _Journal._(
      file,
      _objectAt(jsonDecode(await file.readAsString()), 'the journal root'),
    ).._validate();

    return journal;
  }

  final File file;
  final Map<String, Object?> _data;

  /// The pending turn on this journal: each operation awaits the previous.
  Future<void>? _pendingTurn;

  Map<String, Object?> get operations =>
      _objectAt(_data['operations'], 'operations');

  List<Object?> get effects => switch (_data['effects']) {
    final List<Object?> list => list,
    _ => throw const _CheckFailure('the journal effects are not a list'),
  };

  /// The `requests` or `replays` counts, by operation id.
  Map<String, Object?> counts(String key) => _objectAt(_data[key], key);

  /// Answers [opId] as [function] called with [args]. A repeat verifies the
  /// call against the stored specification, increments requests and replays,
  /// and replays the persisted outcome. A first call stores the operation and
  /// exactly one matching effect row. Either way the effect and its answer
  /// are committed together, before the answer is used. Operations on one
  /// journal serialize, so concurrently awaited callbacks commit in turn.
  Future<MontyValue> execute(
    String opId,
    String function,
    List<String> args,
  ) => _withTurn(() async {
    final spec = _specOf(opId);
    if (spec.function != function || !_listsEqual(spec.args, args)) {
      throw _CheckFailure(
        'operation $opId was called as $function ${jsonEncode(args)}',
      );
    }
    final operations = this.operations;
    final requests = counts('requests');
    final replays = counts('replays');
    if (operations.containsKey(opId)) {
      requests[opId] = _intAt(requests[opId], 'requests $opId') + 1;
      replays[opId] = _intAt(replays[opId], 'replays $opId') + 1;
    } else {
      final record = _specRecord(spec);
      operations[opId] = record;
      effects.add({'id': opId, ...record});
      requests[opId] = 1;
      replays[opId] = 0;
    }
    _validate();
    await _commit();

    return _outcomeAnswer(
      _objectAt(operations[opId], 'operation $opId')['outcome'],
    );
  });

  /// Runs [action] alone among the operations on this journal: each turn
  /// awaits the previous one, and always releases the next.
  Future<T> _withTurn<T>(Future<T> Function() action) async {
    final waiting = _pendingTurn;
    final release = Completer<void>();
    _pendingTurn = release.future;
    try {
      if (waiting != null) {
        await waiting;
      }

      return await action();
    } finally {
      release.complete();
    }
  }

  /// The journal transaction: write the whole document to a sibling
  /// temporary file with a disk flush, and replace the journal by rename, so
  /// an effect and its answer land together.
  Future<void> _commit() async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      const JsonEncoder.withIndent('  ').convert(_data),
      flush: true,
    );
    await temp.rename(file.path);
  }

  void _validate() {
    if (_intAt(_data['version'], 'journal version') != 1) {
      throw const _CheckFailure('the journal version differs');
    }
    final operations = this.operations;
    if (!operations.keys.every(_isKnownId)) {
      throw const _CheckFailure('the journal holds unknown operation ids');
    }
    if (!_setsEqual(operations.keys.toSet(), counts('requests').keys.toSet()) ||
        !_setsEqual(operations.keys.toSet(), counts('replays').keys.toSet())) {
      throw const _CheckFailure(
        'operations, requests and replays key sets differ',
      );
    }
    for (final spec in _opSpecs) {
      final stored = operations[spec.id];
      if (stored != null) {
        if (!_jsonEquals(stored, _specRecord(spec))) {
          throw _CheckFailure(
            'operation ${spec.id} differs from its specification',
          );
        }
      }
    }
    _validateCounts();
    _validateEffects();
  }

  void _validateCounts() {
    final requests = counts('requests');
    final replays = counts('replays');
    for (final entry in requests.entries) {
      final count = _intAt(entry.value, 'requests ${entry.key}');
      if (count < 1) {
        throw _CheckFailure('requests ${entry.key} is not positive');
      }
      if (_intAt(replays[entry.key], 'replays ${entry.key}') != count - 1) {
        throw _CheckFailure('replays ${entry.key} is not requests - 1');
      }
    }
  }

  void _validateEffects() {
    final rows = effects;
    final expected = <String, Object?>{
      for (final MapEntry(:key, :value) in operations.entries)
        key: {'id': key, ..._objectAt(value, 'operation $key')},
    };
    if (rows.length != expected.length) {
      throw const _CheckFailure('the journal holds unmatched effect rows');
    }
    for (final row in rows) {
      final effect = _objectAt(row, 'effect row');
      if (effect['id'] case final String idText) {
        final match = expected.remove(idText);
        if (match == null || !_jsonEquals(effect, match)) {
          throw _CheckFailure(
            'the effect row $idText does not match its operation',
          );
        }
      } else {
        throw const _CheckFailure('an effect row id is not a string');
      }
    }
    if (expected.isNotEmpty) {
      throw _CheckFailure(
        'operations without an effect row: ${expected.keys.toList()}',
      );
    }
  }
}

bool _isKnownId(String id) => _opSpecs.any((spec) => spec.id == id);

_OpSpec _specOf(String opId) {
  for (final spec in _opSpecs) {
    if (spec.id == opId) {
      return spec;
    }
  }
  throw _CheckFailure('unknown operation $opId');
}

Map<String, Object?> _specRecord(_OpSpec spec) => {
  'function': spec.function,
  'args': [...spec.args],
  'outcome': {...spec.outcome},
};

MontyValue _outcomeAnswer(Object? outcome) {
  final record = _objectAt(outcome, 'an outcome');

  return switch (record['kind']) {
    'value' => MontyString(_stringAt(record['value'], 'an outcome value')),
    'exception' => throw ExternalException(
      _outcomeException(
        _stringAt(record['excType'], 'an outcome excType'),
      ),
      _stringAt(record['message'], 'an outcome message'),
    ),
    final kind => throw _CheckFailure('an unknown outcome kind: $kind'),
  };
}

PythonException _outcomeException(String name) {
  for (final value in PythonException.values) {
    if (value.name == name) return value;
  }
  throw _CheckFailure('unknown outcome exception type: $name');
}

// ── Small helpers ────────────────────────────────────────────────────────────

/// The check failure every helper throws, reported by `main`.
final class _CheckFailure implements Exception {
  const _CheckFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

void _bump(Map<String, int> counters, String key) {
  counters.update(key, (count) => count + 1, ifAbsent: () => 1);
}

String _path(String directory, String name) =>
    '$directory${Platform.pathSeparator}$name';

int _positiveWorkerPid(int? pidValue, String what) {
  if (pidValue case final int positive when positive > 0) {
    return positive;
  }
  throw _CheckFailure('the $what worker pid is not positive');
}

String _reportText(MontySnapshot done) =>
    _stringValue(_outputOf(done), 'the report');

MontyValue _outputOf(MontySnapshot done) {
  if (done case final MontyComplete complete) {
    return complete.output;
  }
  throw const _CheckFailure('the feed parked instead of completing');
}

Map<String, Object?> _stubChecks(_AgentState agent) => {
  'toolsStubsExact': agent.tools.stubs == _toolsStubs,
  'humanStubsExact': agent.human.stubs == _humanStubs,
};

Future<void> _writeJson(File file, Map<String, Object?> data) =>
    file.writeAsString(
      const JsonEncoder.withIndent('  ').convert(data),
      flush: true,
    );

Future<void> _writeBytes(File file, List<int> bytes) =>
    file.writeAsBytes(bytes, flush: true);

Map<String, Object?> _objectAt(Object? value, String what) => switch (value) {
  final Map<String, Object?> map => map,
  _ => throw _CheckFailure('$what is not an object'),
};

int _intAt(Object? value, String what) => switch (value) {
  final int number => number,
  _ => throw _CheckFailure('$what is not an integer'),
};

String _stringAt(Object? value, String what) => switch (value) {
  final String text => text,
  _ => throw _CheckFailure('$what is not a string'),
};

List<int> _intsAt(Object? value, String what) => switch (value) {
  final List<Object?> list => [for (final item in list) _intAt(item, what)],
  _ => throw _CheckFailure('$what is not a list'),
};

List<String> _stringsAt(Object? value, String what) => switch (value) {
  final List<Object?> list => [for (final item in list) _stringAt(item, what)],
  _ => throw _CheckFailure('$what is not a list'),
};

int _resultInt(Map<String, Object?> result, String key) =>
    _intAt(result[key], '${result['kind']} $key');

Map<String, Object?> _invocations(Map<String, Object?> result) =>
    _objectAt(result['invocations'], '${result['kind']} invocations');

String _stringValue(MontyValue value, String what) => switch (value) {
  MontyString(value: final text) => text,
  _ => throw _CheckFailure('$what is not a string'),
};

int _intValue(MontyValue value, String what) => switch (value) {
  MontyInt(value: final number) => number,
  _ => throw _CheckFailure('$what is not an integer'),
};

bool _listsEqual<T>(List<T> left, List<T> right) {
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) {
      return false;
    }
  }

  return true;
}

bool _setsEqual<T>(Set<T> left, Set<T> right) =>
    left.length == right.length && left.containsAll(right);

bool _jsonEquals(Object? left, Object? right) => switch ((left, right)) {
  (final Map<String, Object?> leftMap, final Map<String, Object?> rightMap) =>
    leftMap.length == rightMap.length &&
        leftMap.entries.every(
          (entry) =>
              rightMap.containsKey(entry.key) &&
              _jsonEquals(entry.value, rightMap[entry.key]),
        ),
  (final List<Object?> leftList, final List<Object?> rightList) =>
    leftList.length == rightList.length && _listsJsonEqual(leftList, rightList),
  _ => left == right,
};

bool _listsJsonEqual(List<Object?> left, List<Object?> right) {
  for (var index = 0; index < left.length; index++) {
    if (!_jsonEquals(left[index], right[index])) {
      return false;
    }
  }

  return true;
}
