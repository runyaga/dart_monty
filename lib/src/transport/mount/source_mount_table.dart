/// One feed's table over in-memory source mounts.
///
/// The table owns what one feed keeps over its mounts: the leases it holds
/// over their directories. One table belongs to one feed, and the feed's end
/// closes it.
///
/// Internal to the package; nothing here is exported.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:collection/collection.dart';
import 'package:dart_monty/src/protocol/arena_writer.dart';
import 'package:dart_monty/src/protocol/mount/directory_entry.dart';
import 'package:dart_monty/src/protocol/mount/mount_failure.dart';
import 'package:dart_monty/src/protocol/mount/normalize_virtual_path.dart';
import 'package:dart_monty/src/protocol/proto/monty/v1/monty.pb.dart' as pb;
import 'package:dart_monty/src/protocol/python_rules.dart';
import 'package:dart_monty/src/protocol/values/monty_value.dart';
import 'package:dart_monty/src/transport/mount/directory_lease.dart';
import 'package:dart_monty/src/transport/mount/mount_feed_table.dart';
import 'package:dart_monty/src/transport/mount/source_mount_binding.dart';
import 'package:fixnum/fixnum.dart';
import 'package:meta/meta.dart';

part 'parsed_mount_mode.dart';
part 'source_mount.dart';
part 'source_mount_listing.dart';
part 'source_mount_overlay.dart';
part 'source_mount_paths.dart';
part 'source_mount_reads.dart';
part 'source_mount_rename.dart';
part 'source_mount_scan.dart';
part 'source_mount_writes.dart';

/// One feed's table over the source mounts it serves.
@internal
final class SourceMountTable implements MountFeedTable {
  /// Admits the mounts of one feed.
  ///
  /// The list is validated before any lease is acquired, and a failed
  /// acquisition releases the leases already taken.
  SourceMountTable(List<SourceMountBinding> mounts) : _mounts = _admit(mounts);

  final List<_SourceMount> _mounts;

  /// Answers the call in [bytes], or null when no mount covers it.
  ///
  /// The path of the call is measured before it is normalized, and a path
  /// the policy refuses is answered here: the fallback would answer it on
  /// the raw path. A malformed payload is refused as a [FormatException],
  /// as the native table refuses it.
  @override
  Uint8List? call(List<int> bytes) {
    final pb.OsCall call;
    try {
      call = pb.OsCall.fromBuffer(bytes);
    } on Object catch (error) {
      throw FormatException('$error');
    }

    final request = _sourceRequest(call);
    if (request == null) {
      return null;
    }

    final failure = _requestFailure(_mounts, request);
    if (failure != null) {
      return _failureReply(
        call.callId,
        failure,
        existence: request.existence,
      );
    }

    return _answer(call, request);
  }

  /// Releases every lease the table holds. Repeated calls succeed.
  ///
  /// The overlay of a mount is released before its lease, so the entries a
  /// feed retained go with the feed that held them.
  @override
  void close() {
    for (final mount in _mounts) {
      mount.clearOverlay();
      mount.lease.close();
    }
    _mounts.clear();
  }

  /// The answer the table gives the call, or null when the call falls
  /// through to the host's OS handler.
  Uint8List? _answer(pb.OsCall call, _SourceRequest request) {
    if (_readOperations.contains(request.operation)) {
      return _answerRead(_mounts, call, request);
    }

    if (_metadataOperations.contains(request.operation)) {
      return _answerMetadata(_mounts, call, request);
    }

    if (_listingOperations.contains(request.operation)) {
      return _answerListing(_mounts, call, request);
    }

    if (_scanOperations.contains(request.operation)) {
      return _answerScan(_mounts, call, request);
    }

    if (request.operation == pb.OsCall_Call.open) {
      return _answerOpen(_mounts, call, request);
    }

    if (_writeOperations.contains(request.operation)) {
      return _answerWrite(_mounts, call, request);
    }

    if (_mutationOperations.contains(request.operation)) {
      return _answerMutation(_mounts, call, request);
    }

    return _answerRename(_mounts, call, request);
  }
}

/// The bytes the mount [mount] may still spend on one transient result.
///
/// The data the mount retains is charged first: the entries of its overlay
/// hold their share of the budget, and only what is left may be spent on a
/// result that passes through.
int _availableMemory(_SourceMount mount) {
  final limit = mount.binding.configuration.memoryUsageLimit;
  final retained = mount.overlay.usage;

  return retained >= limit ? 0 : limit - retained;
}

/// Answers the call with the failure.
///
/// An existence predicate answers `False` instead of raising: `pathlib`
/// swallows the errors of a refused path.
Uint8List _failureReply(
  int callId,
  MountFailure failure, {
  required bool existence,
}) {
  if (existence) {
    final writer = ArenaWriter();
    final index = writer.add(const MontyBool(false));

    return pb.ResumeCall(
      callId: callId == 0 ? null : callId,
      result: pb.ExtFunctionResult(returnValue: index),
      values: writer.arena,
    ).writeToBuffer();
  }

  return pb.ResumeCall(
    callId: callId == 0 ? null : callId,
    result: pb.ExtFunctionResult(
      error: raisedException(
        failure.excType,
        failure.message,
        failure.attributes,
      ),
    ),
  ).writeToBuffer();
}

/// Validates the list, orders it and acquires the lease of every mount.
///
/// The leases are taken into a temporary owner, so a failed acquisition
/// leaves no lease behind.
List<_SourceMount> _admit(List<SourceMountBinding> mounts) {
  // Every closed mount is refused before the overlaps are judged, the
  // order upstream's spec extraction and table build use.
  mounts.forEach(_requireOpen);
  for (var index = 0; index < mounts.length; index++) {
    _requireDisjoint(mounts[index], mounts, index);
  }

  final ordered = _longestPathFirst(mounts);
  final acquired = <_SourceMount>[];
  try {
    for (final binding in ordered) {
      acquired.add(_SourceMount(binding, _acquireLease(binding)));
    }
  } on Object {
    for (final mount in acquired) {
      mount.lease.close();
    }
    rethrow;
  }

  return acquired;
}

/// Refuses a mount that was closed before the feed admitted it.
void _requireOpen(SourceMountBinding binding) {
  if (!binding.closed) {
    return;
  }

  throw MountFailure(
    excType: 'ValueError',
    message: "mount '${binding.configuration.virtualPath}' is closed",
  );
}

/// Refuses a mount that overlaps a mount already admitted.
///
/// The mounts are judged in the order they were given: each mount is
/// checked against the mounts before it.
void _requireDisjoint(
  SourceMountBinding binding,
  List<SourceMountBinding> mounts,
  int index,
) {
  final path = binding.configuration.virtualPath;
  for (final existing in mounts.take(index)) {
    final existingPath = existing.configuration.virtualPath;
    if (existingPath == path ||
        identical(existing.capability, binding.capability)) {
      throw _overlapFailure(binding, existing);
    }
  }
}

/// The failure of a mount that overlaps a mount already admitted.
///
/// The message names the two virtual paths. Upstream names the two host
/// roots where the virtual paths stand, because a native mount has a host
/// directory and a source mount has none.
// Divergence: C-13: A source mount has no host path, so its virtual path stands where upstream names the host root (upstream crates/monty-fs/src/error.rs:188 at 1.5.0)
// Divergence: C-17: An overlapping mount fails the feed with a parent-side refusal, where upstream builds the table in the worker and raises the ValueError inside the sandbox (upstream crates/monty-fs/src/mount_table.rs:111 at 1.5.0)
MountFailure _overlapFailure(
  SourceMountBinding binding,
  SourceMountBinding existing,
) {
  final path = binding.configuration.virtualPath;
  final existingPath = existing.configuration.virtualPath;

  return MountFailure(
    excType: 'ValueError',
    message:
        "cannot mount '$path' at '$path': it overlaps the mount of "
        "'$existingPath' at '$existingPath'; mounts must have distinct "
        'virtual paths and disjoint host directories',
  );
}

/// Acquires the lease of one mount.
///
/// A source that is closed refuses the acquisition, and the feed learns that
/// the mount is closed.
DirectoryLease _acquireLease(SourceMountBinding binding) {
  try {
    return binding.capability.acquire();
  } on Object catch (error) {
    if (error is! StateError) {
      rethrow;
    }
    throw MountFailure(
      excType: 'ValueError',
      message: "mount '${binding.configuration.virtualPath}' is closed",
    );
  }
}

/// Returns the mounts ordered by their virtual path, longest first.
///
/// The table takes the lease of the longest virtual path first, so the
/// longest-prefix rule has one mount per path. Mounts of the same length
/// keep the order they were given in.
List<SourceMountBinding> _longestPathFirst(List<SourceMountBinding> mounts) {
  final indexed =
      [
        for (var index = 0; index < mounts.length; index++)
          (index, mounts[index]),
      ]..sort((left, right) {
        final byLength = right.$2.configuration.virtualPath.length.compareTo(
          left.$2.configuration.virtualPath.length,
        );
        if (byLength != 0) {
          return byLength;
        }

        return left.$1.compareTo(right.$1);
      });

  return [for (final entry in indexed) entry.$2];
}
