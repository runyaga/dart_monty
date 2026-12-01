@TestOn('vm')
@Tags(['acceptance'])
library;

import 'package:test/test.dart';

import '../legacy/core/unit/mount/browser_mount_case_runner.dart';
import '../legacy/core/unit/mount/browser_mount_records.dart';
import '../support/source_mount_native_pool.dart';

void main() {
  final records = portableBrowserMountRecords().toList();
  test('all portable records have distinct IDs', () {
    expect(records, hasLength(118));
    expect(records.map((record) => record['id']).toSet(), hasLength(118));
  });
  for (final transport in ['process', 'ffi', 'auto', 'ffiWasm']) {
    group(transport, () {
      for (final record in records) {
        test(record['id']! as String, () async {
          final expected = record['expected']! as Map<String, Object?>;
          expect(
            record['feeds'],
            hasLength((expected['observations']! as List).length),
          );
          final verdict = await withSourceMountPool(
            transport,
            (pool) => pool.withSession(
              (session) => runBrowserMountCase(session, record),
            ),
            requestTimeout: browserMountPoolRequestTimeout(record),
          );
          expect(verdict['matched'], true, reason: '${verdict['differences']}');
        }, timeout: const Timeout(Duration(seconds: 120)));
      }
    }, tags: transport == 'ffiWasm' ? ['wasm-host'] : null);
  }
}
