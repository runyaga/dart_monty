@TestOn('vm')
@Tags(['acceptance'])
library;

import 'package:test/test.dart';

import '../support/source_mount_native_pool.dart';
import 'source_mount_acceptance.dart';
import 'source_mount_disposal.dart';
import 'source_mount_lifetime.dart';
import 'source_mount_pool.dart';
import 'source_mount_terminal.dart';

void main() {
  for (final transport in ['process', 'ffi', 'auto', 'ffiWasm']) {
    group(transport, () {
      Future<void> withPool(
        Future<void> Function(SourceMountCheckout) body, {
        int maxProcesses = 1,
        Duration? requestTimeout,
      }) => withSourceMountPool(
        transport,
        (pool) => body(pool.checkout),
        maxProcesses: maxProcesses,
        requestTimeout: requestTimeout,
      );
      sourceMountAcceptance(withPool);
      sourceMountLifetime(withPool);
      sourceMountTerminal(withPool);
      sourceMountDisposal(
        (body) => withSourceMountInterpreter(transport, body),
      );
    }, tags: transport == 'ffiWasm' ? ['wasm-host'] : null);
  }
}
