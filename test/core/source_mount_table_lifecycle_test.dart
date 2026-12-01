@TestOn('vm')
library;

import 'package:dart_monty/src/protocol/mount/mount_configuration.dart';
import 'package:dart_monty/src/protocol/mount/mount_failure.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/transport/mount/directory_capability.dart';
import 'package:dart_monty/src/transport/mount/directory_lease.dart';
import 'package:dart_monty/src/transport/mount/source_mount_binding.dart';
import 'package:dart_monty/src/transport/mount/source_mount_table.dart';
import 'package:test/test.dart';

void main() {
  test('table releases retained storage leases after capability close', () {
    final first = _Capability();
    final second = _Capability();
    final table = SourceMountTable([
      _binding(first, '/first'),
      _binding(second, '/second'),
    ]);
    expect(first.leases, hasLength(1));
    expect(second.leases, hasLength(1));
    first.leases.single.mutations.replaceFile('seed', [9]);
    final snapshotLease = first.acquire();
    expect(snapshotLease.snapshot().files['seed'], [9]);
    snapshotLease.close();
    first.close();
    second.close();
    expect(first.acquire, throwsStateError);
    expect(first.leases.first.snapshot().files['seed'], [9]);
    expect(second.leases.single.snapshot().files['seed'], [1, 2]);
    table
      ..close()
      ..close();
    for (final lease in [...first.leases, ...second.leases]) {
      expect(lease.snapshot, throwsStateError);
    }
    expect(
      table.call(pb.OsCall(callId: 1, exists: '/first/seed').writeToBuffer()),
      isNull,
    );
  });

  test('failed admission releases earlier leases over real storage', () {
    final first = _Capability();
    final second = _Capability()..close();
    addTearDown(first.close);
    expect(
      () => SourceMountTable([
        _binding(first, '/longer'),
        _binding(second, '/short'),
      ]),
      throwsA(isA<MountFailure>()),
    );
    expect(first.leases, hasLength(1));
    expect(first.leases.single.snapshot, throwsStateError);
    expect(second.leases, isEmpty);
    final retained = first.acquire();
    expect(retained.snapshot().files['seed'], [1, 2]);
    retained.close();
  });

  test('invalid mount lists acquire no leases', () {
    final capability = _Capability();
    addTearDown(capability.close);
    expect(
      () => SourceMountTable([
        _binding(capability, '/same'),
        _binding(capability, '/same'),
      ]),
      throwsA(isA<MountFailure>()),
    );
    expect(capability.leases, isEmpty);
  });
}

SourceMountBinding _binding(DirectoryCapability capability, String path) =>
    SourceMountBinding(
      configuration: MountConfiguration(
        virtualPath: path,
        mode: 'read-write',
        writeBytesLimit: null,
        memoryUsageLimit: 1000000,
      ),
      capability: capability,
      closed: false,
    );

final class _Capability implements DirectoryCapability {
  final backing = DirectoryCapability.memory(
    files: {
      'seed': [1, 2],
    },
    directories: {},
    storageBytesLimit: 1000000,
  );
  final leases = <DirectoryLease>[];
  @override
  DirectoryLease acquire() {
    final lease = backing.acquire();
    leases.add(lease);
    return lease;
  }

  @override
  void close() => backing.close();
}
