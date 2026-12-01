/// The host's native mount service.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:dart_monty/src/protocol/monty_error.dart';
import 'package:dart_monty/src/protocol/raised_record.dart';
import 'package:dart_monty/src/transport/mount/native_host_path.dart';
import 'package:dart_monty/src/transport/mount/native_mount_bindings.dart';
import 'package:dart_monty/src/transport/mount/native_mount_lookup.dart';
import 'package:dart_monty/src/transport/mount/native_mount_service.dart';
import 'package:ffi/ffi.dart';

/// The host's native mount service.
NativeMountService platformNativeMountService() =>
    const _NativeMountServiceFfi();

/// The native symbols resolved by the creating isolate.
NativeMountBindings get _bindings => nativeMountLookup.bindings;

/// The native mount service backed by the worker library.
final class _NativeMountServiceFfi implements NativeMountService {
  /// Creates the service without resolving native symbols.
  const _NativeMountServiceFfi();

  @override
  NativeMountRoot openRoot({
    required String hostPath,
    required String virtualPath,
    required String mode,
    required int? writeBytesLimit,
    required int memoryUsageLimit,
  }) {
    final bindings = _bindings;
    if (writeBytesLimit != null && writeBytesLimit < 0) {
      throw RangeError.range(writeBytesLimit, 0, null, 'writeBytesLimit');
    }
    if (memoryUsageLimit < 0) {
      throw RangeError.range(memoryUsageLimit, 0, null, 'memoryUsageLimit');
    }

    return using((arena) {
      final id = bindings.open(
        _string(arena, virtualPath),
        _string(arena, hostPath),
        _string(arena, mode),
        writeBytesLimit ?? -1,
        memoryUsageLimit,
      );
      if (id < 0) {
        final message = _lastError(bindings);
        final (name, value) = switch (message) {
          final text when text.startsWith('Invalid mode') => ('mode', mode),
          final text when text.startsWith('virtual path') => (
            'virtualPath',
            virtualPath,
          ),
          _ => ('hostPath', hostPath),
        };
        throw ArgumentError.value(value, name, message);
      }
      try {
        return _readRoot(bindings, arena, id);
      } catch (_) {
        bindings.release(Pointer.fromAddress(id));
        rethrow;
      }
    });
  }

  @override
  NativeMountTable beginFeed(List<NativeMountRoot> roots) {
    final nativeRoots = roots.cast<_NativeMountRoot>();
    for (final root in nativeRoots) {
      if (root._closed) {
        throw StateError("mount '${root.virtualPath}' is closed");
      }
    }

    return using((arena) {
      // A list is not Finalizable: keep every root alive until Rust has cloned
      // its capability, even when the caller supplied a temporary list.
      final lease = _RootLease(nativeRoots);
      final ids = arena<Int64>(nativeRoots.isEmpty ? 1 : nativeRoots.length);
      for (final (index, root) in lease.roots.indexed) {
        ids[index] = root._id;
      }
      final bindings = _bindings;
      final id = bindings.beginFeed(ids, nativeRoots.length);
      if (id < 0) {
        throw recordError(
          RaisedRecord('ValueError', _lastError(bindings), const []),
        );
      }

      return _NativeMountTable._(bindings, id);
    });
  }

  @override
  String get lookupRoute => _bindings.route;
}

/// An opened directory capability, owned by the creating isolate.
final class _NativeMountRoot implements NativeMountRoot, Finalizable {
  _NativeMountRoot._(
    this._serviceBindings,
    this._id,
    this.hostPath,
    this.virtualPath,
  ) {
    _serviceBindings.finalizer.attach(
      this,
      Pointer.fromAddress(_id),
      detach: this,
    );
  }

  /// Canonical path of the opened host directory, retained after close.
  @override
  final String hostPath;

  /// Normalised absolute virtual path, retained after close.
  @override
  final String virtualPath;

  final NativeMountBindings _serviceBindings;
  final int _id;
  bool _closed = false;

  /// Releases this root. Tables already built keep their own capability.
  @override
  void close() {
    if (_closed) return;
    _serviceBindings.close(_id);
    // Keep the finalizer attached: it releases the native closed-root label
    // on collection. close() releases the directory descriptor immediately.
    _closed = true;
  }
}

/// One feed's overlay and budgets, owned by the feed owner.
final class _NativeMountTable implements NativeMountTable, Finalizable {
  _NativeMountTable._(this._serviceBindings, this._id) {
    _serviceBindings.finalizer.attach(
      this,
      Pointer.fromAddress(_id),
      detach: this,
    );
  }

  final NativeMountBindings _serviceBindings;
  final int _id;
  bool _closed = false;

  /// Answers an OsCall protobuf with a ResumeCall, or null if unhandled.
  @override
  Uint8List? call(List<int> bytes) {
    if (_closed) throw StateError('mount table is closed');

    return using((arena) {
      final input = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
      input.asTypedList(bytes.length).setAll(0, bytes);

      return _output(
        arena,
        (out, length) =>
            _serviceBindings.call(_id, input, bytes.length, out, length),
        _serviceBindings,
      );
    });
  }

  /// Discards the table and all overlay data. Idempotent.
  @override
  void close() {
    if (_closed) return;
    _serviceBindings.endFeed(_id);
    _serviceBindings.finalizer.detach(this);
    _closed = true;
  }
}

_NativeMountRoot _readRoot(NativeMountBindings bindings, Arena arena, int id) {
  final info =
      _output(
        arena,
        (out, length) => bindings.rootInfo(id, out, length),
        bindings,
      ) ??
      (throw StateError('native root info was not handled'));
  // Only the host delimiter is structural; virtual labels may contain NUL.
  final split = info.indexOf(0);

  return _NativeMountRoot._(
    bindings,
    id,
    withoutExtendedPrefix(utf8.decode(info.sublist(0, split))),
    utf8.decode(info.sublist(split + 1)),
  );
}

String _lastError(NativeMountBindings bindings) {
  final message = bindings.lastError().ref;

  return utf8.decode(message.data.asTypedList(message.length));
}

Pointer<MountString> _string(Arena arena, String value) {
  final bytes = utf8.encode(value);
  final data = arena<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  data.asTypedList(bytes.length).setAll(0, bytes);
  final view = arena<MountString>();
  view.ref
    ..data = data
    ..length = bytes.length;

  return view;
}

Uint8List? _output(
  Arena arena,
  int Function(Pointer<Pointer<Uint8>>, Pointer<UintPtr>) operation,
  NativeMountBindings bindings,
) {
  final out = arena<Pointer<Uint8>>();
  final length = arena<UintPtr>();
  final status = operation(out, length);
  if (status < 0) throw FormatException(_lastError(bindings));
  if (status == 0) return null;
  try {
    return Uint8List.fromList(out.value.asTypedList(length.value));
  } finally {
    bindings.free(out.value, length.value);
  }
}

// Finalizable keeps its fields reachable through the entire lexical scope.
final class _RootLease implements Finalizable {
  const _RootLease(this.roots);
  final List<_NativeMountRoot> roots;
}
