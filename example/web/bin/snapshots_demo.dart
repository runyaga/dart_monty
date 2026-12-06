/// Time-Travel & Portable Snapshots demo: idle session `dump()` and
/// `loadSession()`, worker pool wipe, base64 snapshot import/export, and
/// parallel side-by-side branching from any checkpoint.
///
/// Exposes `window.SnapshotsDemo` (`runStep`, `restoreCheckpoint`,
/// `importSnapshot`, `destroyWorker`, `forkCompare`). Each action returns a
/// Promise of a JSON string. `web/snapshots.html` holds the Python presets and
/// the upload and download controls. Run its setup preset first: it defines
/// the dataclass `Entry`, the `ledger` list and `balance()`, which later
/// presets reuse as session globals. After setup,
/// `JSON.parse(await window.SnapshotsDemo.runStep('balance()')).value` is `47`.
///
/// Idle `session.dump()` bytes need `loadSession`. Suspended snapshot bytes
/// need `loadSnapshot`, as in the visualizer demo. The `.monty` files of the
/// two demos are not interchangeable and the wrong loader throws `StateError`.
/// See https://github.com/runyaga/dart_monty/blob/main/docs/concepts/snapshots.md.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart';
import 'package:web_example/demo_bridge.dart';
import 'package:web_example/demo_pool.dart';
import 'package:web_example/demo_ready.dart';

// Feeds stop after 5 seconds or 16 MiB. Recursion depth and suspension count
// keep their defaults of 1000.
const _demoLimits = ResourceLimits(
  maxFeedDuration: Duration(seconds: 5),
  maxMemory: 16 * 1024 * 1024,
);

/// The demo's pool, its current session and its saved checkpoints.
final class _SnapshotsController {
  _SnapshotsController(this._pool, this._session);

  /// Starts a pool with one session, or closes the pool if the checkout
  /// fails.
  static Future<_SnapshotsController> start() async {
    // Three slots: one retained session plus two parallel `forkCompare`
    // branches.
    final pool = await startDemoPool(maxProcesses: 3);
    var started = false;
    try {
      final session = await pool.checkout(limits: _demoLimits);
      started = true;

      return _SnapshotsController(pool, session);
    } finally {
      if (!started) await pool.close();
    }
  }

  Monty _pool;
  MontySession? _session;
  var _nextCheckpointId = 1;
  final _checkpoints = <String, Uint8List>{};

  // The checked-out session keeps its Python globals across feeds until it is
  // closed. Forks load a checkpoint into separate sessions and leave this one
  // unchanged. See https://runyaga.github.io/dart_monty/getting-started/dart.html.
  Future<MontySession> _ensureSession() async =>
      _session ??= await _pool.checkout(limits: _demoLimits);

  String _saveCheckpoint(Uint8List bytes) {
    final id = 'cp-${_nextCheckpointId++}';
    _checkpoints[id] = bytes;

    return id;
  }

  Future<Map<String, Object?>> runStep(String code) async {
    final session = await _ensureSession();
    // `value` is the last expression as a `MontyValue` (`MontyNone()` when the
    // code ends in a statement). The setup preset ends in an f-string, so its
    // value is a `MontyString`.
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
    final fresh = await _pool.checkout(limits: _demoLimits);
    var loaded = false;
    try {
      await fresh.loadSession(bytes);
      loaded = true;
    } finally {
      if (!loaded) await fresh.close();
    }
    _session = fresh;
    final id = existingId ?? _saveCheckpoint(bytes);

    return {
      'ok': true,
      'checkpointId': id,
      'bytes': bytes.length,
      'base64': base64Encode(bytes),
    };
  }

  Future<Map<String, Object?>> restoreCheckpoint(String id) async {
    final bytes = _checkpoints[id];
    if (bytes == null) return {'ok': false, 'error': 'Unknown checkpoint: $id'};

    return _restoreBytes(bytes, existingId: id);
  }

  Future<Map<String, Object?>> importSnapshot(String base64Data) async {
    final Uint8List bytes;
    try {
      bytes = base64Decode(base64Data.trim());
    } on FormatException catch (error) {
      return {'ok': false, 'error': 'Invalid snapshot bytes: $error'};
    }

    try {
      return await _restoreBytes(bytes);
      // Library defect: no dump-kind reader, wrong-kind loads throw StateError.
    } on Object catch (error) {
      return {'ok': false, 'error': formatDemoError(error)};
    }
  }

  /// Recreates the pool and an empty active session. Saved checkpoint bytes
  /// and the checkpoint id counter stay, so earlier checkpoints still restore.
  Future<Map<String, Object?>> destroyWorker() async {
    final oldSession = _session;
    _session = null;
    final oldPool = _pool;
    try {
      if (oldSession != null) await oldSession.close();
    } finally {
      await oldPool.close();
    }
    final freshPool = await startDemoPool(maxProcesses: 3);
    _pool = freshPool;
    _session = await freshPool.checkout(limits: _demoLimits);

    return {
      'ok': true,
      'message': 'Worker pool destroyed and recreated empty.',
    };
  }

  Future<Map<String, Object?>> forkCompare(String payloadJson) async {
    final payload = decodeJsonObject(payloadJson);
    final id = jsonOptionalString(payload, 'checkpointId');
    final codeA = jsonStringField(payload, 'codeA');
    final codeB = jsonStringField(payload, 'codeB');
    final bytes = id == null ? null : _checkpoints[id];
    if (bytes == null) {
      return {'ok': false, 'error': 'Select a checkpoint first'};
    }

    Future<Map<String, Object?>> runBranch(String code) async {
      try {
        return await _pool.withSession(
          limits: _demoLimits,
          (branch) async {
            await branch.loadSession(bytes);

            return runFeedWithPrints(branch, code);
          },
        );
      } on Exception catch (error) {
        return {'ok': false, 'error': formatDemoError(error)};
      }
    }

    final (branchA, branchB) = await (runBranch(codeA), runBranch(codeB)).wait;

    return {'ok': true, 'branchA': branchA, 'branchB': branchB};
  }
}

Future<void> main() async {
  final _SnapshotsController controller;
  try {
    controller = await _SnapshotsController.start();
  } on Exception catch (error) {
    montyDemoFailed('snapshots_demo', 'Monty.start failed: $error');

    return;
  }

  exposeDemoApi('SnapshotsDemo', {
    'runStep': asyncJsonAction1(controller.runStep),
    'restoreCheckpoint': asyncJsonAction1(controller.restoreCheckpoint),
    'importSnapshot': asyncJsonAction1(controller.importSnapshot),
    'destroyWorker': asyncJsonAction(controller.destroyWorker),
    'forkCompare': asyncJsonAction1(controller.forkCompare),
  });
  montyDemoReady('snapshots_demo');
}
