/// Time-Travel & Portable Snapshots demo: dump(), loadSession(), worker wipe,
/// .monty download/upload, and side-by-side branching from any checkpoint.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

Monty? _pool;
MontySession? _session;
int _nextCheckpointId = 1;
final Map<String, Uint8List> _checkpoints = <String, Uint8List>{};

const _demoLimits = ResourceLimits(
  maxFeedDuration: Duration(seconds: 5),
  maxMemory: 16 * 1024 * 1024,
);

Future<MontySession> _ensureSession() async {
  final existing = _session;
  if (existing != null) return existing;
  final pool = _pool ?? await startDemoPool(maxProcesses: 3);
  _pool = pool;
  final created = await pool.checkout(limits: _demoLimits);
  _session = created;

  return created;
}

String _saveCheckpoint(Uint8List bytes) {
  final id = 'cp-${_nextCheckpointId++}';
  _checkpoints[id] = bytes;

  return id;
}

Future<Map<String, Object?>> _runStep(String code) async {
  final session = await _ensureSession();
  final result = await runFeedWithPrints(session, code);
  if (result['ok'] != true) return result;
  final bytes = await session.dump();
  final id = _saveCheckpoint(bytes);

  return {
    ...result,
    'checkpointId': id,
    'bytes': bytes.length,
    'base64': base64Encode(bytes),
  };
}

Future<Map<String, Object?>> _restoreBytes(
  Uint8List bytes, {
  String? existingId,
}) async {
  final oldSession = _session;
  _session = null;
  if (oldSession != null) await oldSession.close();
  final fresh = await _ensureSession();
  await fresh.loadSession(bytes);
  final id = existingId ?? _saveCheckpoint(bytes);

  return {
    'ok': true,
    'checkpointId': id,
    'bytes': bytes.length,
    'base64': base64Encode(bytes),
  };
}

Future<Map<String, Object?>> _restoreCheckpoint(String id) async {
  final bytes = _checkpoints[id];
  if (bytes == null) return {'ok': false, 'error': 'Unknown checkpoint: $id'};

  return _restoreBytes(bytes, existingId: id);
}

Future<Map<String, Object?>> _importSnapshot(String base64Data) async {
  final Uint8List bytes;
  try {
    bytes = base64Decode(base64Data.trim());
  } on FormatException catch (error) {
    return {'ok': false, 'error': 'Invalid snapshot bytes: $error'};
  }

  return _restoreBytes(bytes);
}

Future<Map<String, Object?>> _destroyWorker() async {
  final oldSession = _session;
  _session = null;
  if (oldSession != null) await oldSession.close();
  final oldPool = _pool;
  _pool = null;
  if (oldPool != null) await oldPool.close();
  final freshPool = await startDemoPool(maxProcesses: 3);
  _pool = freshPool;
  _session = await freshPool.checkout(limits: _demoLimits);

  return {'ok': true, 'message': 'Worker pool destroyed and recreated empty.'};
}

Future<Map<String, Object?>> _forkCompare(String payloadJson) async {
  final payload = jsonDecode(payloadJson) as Map<String, Object?>;
  final id = payload['checkpointId'] as String?;
  final codeA = payload['codeA'] as String? ?? '';
  final codeB = payload['codeB'] as String? ?? '';
  final bytes = id == null ? null : _checkpoints[id];
  if (bytes == null) return {'ok': false, 'error': 'Select a checkpoint first'};
  final pool = _pool ?? await startDemoPool(maxProcesses: 3);
  _pool = pool;

  Future<Map<String, Object?>> runBranch(String code) => pool.withSession(
    limits: _demoLimits,
    (branch) async {
      await branch.loadSession(bytes);

      return runFeedWithPrints(branch, code);
    },
  );

  final (branchA, branchB) = await (runBranch(codeA), runBranch(codeB)).wait;

  return {'ok': true, 'branchA': branchA, 'branchB': branchB};
}

Future<void> main() async {
  try {
    await _ensureSession();
  } on Object catch (error) {
    montyDemoFailed('snapshots_demo', 'Monty.start failed: $error');

    return;
  }

  exposeDemoApi('SnapshotsDemo', {
    'runStep': asyncJsonAction1(_runStep),
    'restoreCheckpoint': asyncJsonAction1(_restoreCheckpoint),
    'importSnapshot': asyncJsonAction1(_importSnapshot),
    'destroyWorker': asyncJsonAction(_destroyWorker),
    'forkCompare': asyncJsonAction1(_forkCompare),
  });
  montyDemoReady('snapshots_demo');
}
