@TestOn('vm || browser')
@Tags(['worker', 'cell', 'acceptance'])
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dart_monty/dart_monty.dart'
    hide MontyError, MontySyntaxError, MontyTypingError;
import 'package:dart_monty/src/core/monty.dart';
import 'package:dart_monty/src/core/proto_session.dart';
import 'package:dart_monty/src/core/worker_pool.dart';
import 'package:test/test.dart';

import '_dump_150_160_oracle.g.dart';

void main() {
  const isVm = bool.fromEnvironment('dart.library.io');
  crossVersionDumpTests(isVm ? 'vm' : 'browser', startMonty, wasm32: !isVm);
  if (isVm) {
    crossVersionDumpTests(
      'ffi',
      (options) => Monty.start(
        maxProcesses: options.maxProcesses,
        backend: MontyBackend.ffi,
      ),
    );
  }
}

Future<Monty> _pool(
  Future<Monty> Function(PoolOptions) start, {
  required int processes,
}) async {
  final pool = await start(PoolOptions(maxProcesses: processes));
  addTearDown(pool.close);
  return pool;
}

Future<MontySession> _open(Monty pool, SessionConfig config) async {
  final session = await pool.checkoutWith(config);
  addTearDown(session.close);
  return session;
}

Uint8List _unhex(String hex) => Uint8List.fromList([
  for (var i = 0; i < hex.length; i += 2)
    int.parse(hex.substring(i, i + 2), radix: 16),
]);

/// Rows whose dumps hold a dict or set keyed by an identity-hashed value.
/// Upstream persists identity hashes computed from a pointer-width heap id,
/// so a 64-bit dump loses those lookups on a wasm32 worker (#996).
const _wasm32IdentityKeyRows = {'external_identity', 'async_identity'};

void crossVersionDumpTests(
  String label,
  Future<Monty> Function(PoolOptions) start, {
  String? upstreamRecords,
  bool wasm32 = false,
}) {
  final rows = (jsonDecode(crossVersionDumpRecords) as List<dynamic>)
      .cast<Map<String, dynamic>>()
      .where((row) => !wasm32 || !_wasm32IdentityKeyRows.contains(row['name']));
  for (final row in rows) {
    final outcomes = row['outcomes'] as Map<String, dynamic>;
    final expected = outcomes['1.6.0'] as Map<String, dynamic>;
    test('dump compatibility ${row['producer']} -> 1.6.0 '
        '${row['name']} ($label)', () async {
      if (upstreamRecords != null) {
        expect(crossVersionDumpRecords, upstreamRecords);
      }
      // generate_dump_oracle.py's upstream 1.5.0 probe supplies rollback rows.
      if (row['producer'] == '1.6.0') {
        final rollback = outcomes['1.5.0'] as Map<String, dynamic>;
        if (row['name'] == 'dictionary_set') {
          expect(rollback, expected);
          expect(rollback['phase'], 'continue');
          expect(rollback, contains('value'));
        } else {
          expect(rollback, {
            'phase': 'load',
            'error': startsWith(
              'RuntimeError: protocol violation: failed to load session: '
              'malformed dump payload:',
            ),
          });
        }
      }
      final pool = await _pool(start, processes: 1);
      final session = await _open(
        pool,
        const SessionConfig(
          limits: ResourceLimits(maxFeedDuration: Duration(seconds: 10)),
        ),
      );
      final dump = _unhex(row['dump'] as String);
      expect(ByteData.sublistView(dump).getUint16(6, Endian.little), 15);
      await session.loadSession(dump);
      expect(expected['phase'], 'continue');
      final continuation = row['continuation'] as String;
      if (expected.containsKey('value')) {
        expect(
          await session.feedRun(continuation),
          MontyString(expected['value'] as String),
        );
      } else {
        try {
          await session.feedRun(continuation);
          fail('the restored function must raise');
        } on MontyRuntimeError catch (error) {
          expect(error.toString(), expected['error']);
          expect(
            [
              for (final frame in error.traceback)
                {
                  'filename': frame.filename,
                  'line': frame.line,
                  'column': frame.column,
                  'end_line': frame.endLine,
                  'end_column': frame.endColumn,
                  'function_name': frame.functionName,
                  'source_line': frame.sourceLine,
                },
            ],
            expected['frames'],
          );
        }
      }
    });
  }
}
