part of 'source_mount_table.dart';

/// The operations that write a file of the source of a mount.
const Set<pb.OsCall_Call> _writeOperations = {
  pb.OsCall_Call.writeText,
  pb.OsCall_Call.writeBytes,
  pb.OsCall_Call.appendText,
  pb.OsCall_Call.appendBytes,
};

/// The operations that mutate the directories of the source of a mount.
const Set<pb.OsCall_Call> _mutationOperations = {
  pb.OsCall_Call.mkdir,
  pb.OsCall_Call.unlink,
  pb.OsCall_Call.rmdir,
};

/// The payload of an open that writes no byte.
const _WritePayload _emptyPayload = (bytes: <int>[], count: 0);

/// Answers an open of a file of the source of a mount.
///
/// The mode is parsed before the request is routed, as the pinned reader
/// parses the mode into the request it routes. A read mode needs the file
/// to be there, a write mode empties it, and an append mode creates it when
/// it is missing. An open spends none of the write budget of the feed.
Uint8List? _answerOpen(
  List<_SourceMount> mounts,
  pb.OsCall call,
  _SourceRequest request,
) {
  final parsed = _parseMountMode(call.open.mode);
  final mode = parsed.mode;
  if (mode == null) {
    return _modeFailureReply(call.callId, parsed.error, request.path);
  }
  final normalized = normalizeVirtualPath(request.path);
  final mount = _mountFor(mounts, normalized);
  if (mount == null) {
    return null;
  }

  return _openMount(mount, call, request, normalized, mode);
}

/// Answers the open of the file the mount serves.
///
/// The read-only gate comes first, and it refuses only the modes that
/// create or empty a file.
Uint8List? _openMount(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String normalized,
  _ParsedMountMode mode,
) {
  final mountMode = mount.binding.configuration.mode;
  if (mountMode == 'read-only' && mode.creating) {
    return _failureReply(
      call.callId,
      _readOnlyFailure(request.path),
      existence: false,
    );
  }
  final relative = _relativeMountPath(normalized, mount.virtualPath);
  if (mode.readable) {
    return _openRead(mount, call, relative, request, mode);
  }
  if (mountMode == 'overlay') {
    return _openOverlay(mount, call, relative, request, mode);
  }

  return _openSource(mount, call, relative, request, mode);
}

/// Answers the open of a file the mount reads.
///
/// The file has to be there: the overlay answers first, and its tombstone
/// hides the file of the source.
Uint8List? _openRead(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  _SourceRequest request,
  _ParsedMountMode mode,
) {
  final failure = _openReadFailure(mount, relative, request.path);
  if (failure != null) {
    return _failureReply(call.callId, failure, existence: false);
  }

  return _handleReply(
    call.callId,
    normalizeVirtualPath(request.path),
    mode.canonical,
  );
}

/// The reply of a mode the pinned parser refuses.
Uint8List _modeFailureReply(int callId, String? error, String mode) =>
    _failureReply(
      callId,
      MountFailure(excType: 'ValueError', message: error ?? mode),
      existence: false,
    );

/// The failure of a read mode whose file is not there, or null when the
/// file is there.
///
/// The overlay answers first: its file is the file the mount shows, and its
/// tombstone hides the file of the source.
MountFailure? _openReadFailure(
  _SourceMount mount,
  String relative,
  String path,
) {
  final entry = _overlayVisibleEntry(mount, relative);
  if (entry == null) {
    return _absentFailure(mount, relative, path);
  }
  if (entry.isDirectory) {
    return _isADirectory(path);
  }

  return null;
}

/// Answers an open of a file in the source of the mount.
///
/// A write mode empties the file it names, and an append mode creates it
/// when it is missing. The file an append mode names keeps its bytes.
Uint8List? _openSource(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  _SourceRequest request,
  _ParsedMountMode mode,
) {
  final path = request.path;
  if (!mode.truncating) {
    final entry = mount.lease.lookup(relative);
    if (entry != null) {
      if (entry.isDirectory) {
        return _failureReply(
          call.callId,
          _isADirectory(path),
          existence: false,
        );
      }

      return _handleReply(
        call.callId,
        normalizeVirtualPath(path),
        mode.canonical,
      );
    }
  }
  final failure = _replaceSourceFile(mount, relative, path, const []);
  if (failure != null) {
    return _failureReply(call.callId, failure, existence: false);
  }

  return _handleReply(call.callId, normalizeVirtualPath(path), mode.canonical);
}

/// Answers an open of a file in the overlay of the mount.
///
/// A write mode empties the file it names in the overlay, and an append
/// mode creates it there when it is missing. A file of the source that an
/// append mode names keeps its place: the overlay does not copy it, as the
/// pinned reader does not copy it either.
Uint8List? _openOverlay(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  _SourceRequest request,
  _ParsedMountMode mode,
) {
  final path = request.path;
  final failure = mode.truncating
      ? _publishOverlayFile(mount, relative, path, _emptyPayload)
      : _ensureOverlayAppendTarget(mount, relative, path);
  if (failure != null) {
    return _failureReply(call.callId, failure, existence: false);
  }

  return _handleReply(call.callId, normalizeVirtualPath(path), mode.canonical);
}

/// Creates the file an append mode names in the overlay of the mount, when
/// it is not there.
///
/// A file of the source keeps its place, and the overlay holds nothing for
/// it. A tombstone names no file, so the overlay may create one over it.
// Upstream: crates/monty-fs/src/overlay.rs:231 at 9ccbaffd.
MountFailure? _ensureOverlayAppendTarget(
  _SourceMount mount,
  String relative,
  String path,
) {
  final entry = mount.overlay[relative];
  if (_overlayIsFile(entry)) {
    return null;
  }
  if (entry is _OverlayDirectory) {
    return _isADirectory(path);
  }
  if (entry == null) {
    final source = mount.lease.lookup(relative);
    if (source != null) {
      return source.isDirectory ? _isADirectory(path) : null;
    }
  }
  final parents = _overlayParents(mount, relative, path);
  if (parents != null) {
    return parents;
  }
  if (!_overlayInsert(
    mount,
    relative,
    _OverlayFile(Uint8List(0), _overlayNow()),
  )) {
    return _memoryFailure(mount.binding.configuration.memoryUsageLimit);
  }

  return null;
}

/// Replaces the file at [relative] with [bytes], or the failure that
/// refused the replacement.
MountFailure? _replaceSourceFile(
  _SourceMount mount,
  String relative,
  String path,
  List<int> bytes,
) {
  try {
    mount.lease.mutations.replaceFile(relative, bytes);
  } on DirectoryMutationFailure catch (failure) {
    return _mutationFailure(failure, path);
  }

  return null;
}

/// Answers the call with the handle of the file it opened.
///
/// The handle names the path the call named, in its canonical form, and the
/// canonical mode of the call.
Uint8List _handleReply(int callId, String path, String mode) =>
    _valueReply(callId, MontyFileHandle(path, mode));

/// The bytes one write call carries, and the count it answers.
///
/// A text write answers the number of characters it wrote, and a byte write
/// the number of bytes.
typedef _WritePayload = ({List<int> bytes, int count});

/// Answers a write to the source of a mount.
///
/// The read-only gate comes first, as the pinned reader refuses a mutation
/// before the backend sees the call. The write budget is checked before the
/// file is validated, as the pinned reader checks it before it opens the
/// file. A mount in overlay mode writes into its overlay, and the source
/// stays as it is.
Uint8List? _answerWrite(
  List<_SourceMount> mounts,
  pb.OsCall call,
  _SourceRequest request,
) {
  final normalized = normalizeVirtualPath(request.path);
  final mount = _mountFor(mounts, normalized);
  if (mount == null) {
    return null;
  }
  final mode = mount.binding.configuration.mode;
  if (mode == 'read-only') {
    return _failureReply(
      call.callId,
      _readOnlyFailure(request.path),
      existence: false,
    );
  }
  final payload = _writePayload(call, request);
  if (payload == null) {
    return null;
  }
  final relative = _relativeMountPath(normalized, mount.virtualPath);
  if (mode == 'overlay') {
    return _writeOverlay(mount, call, request, relative, payload);
  }
  final refusal = mount.checkWriteBytes(payload.bytes.length);
  if (refusal != null) {
    return _failureReply(call.callId, refusal, existence: false);
  }

  return _writeSource(mount, call, request, relative, payload);
}

/// Writes the payload of the call to the source of the mount.
Uint8List? _writeSource(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String relative,
  _WritePayload payload,
) {
  return switch (request.operation) {
    pb.OsCall_Call.writeText || pb.OsCall_Call.writeBytes => _writeSourceFile(
      mount,
      call,
      relative,
      request.path,
      payload,
    ),
    pb.OsCall_Call.appendText ||
    pb.OsCall_Call.appendBytes => _appendSourceFile(
      mount,
      call,
      relative,
      request.path,
      payload,
    ),
    _ => null,
  };
}

/// Answers a mutation of the directories of the source of a mount.
///
/// The read-only gate comes first, as the pinned reader refuses a mutation
/// before the backend sees the call. A mount in overlay mode changes its
/// overlay, and the source stays as it is. A mutation spends none of the
/// write budget of the feed.
Uint8List? _answerMutation(
  List<_SourceMount> mounts,
  pb.OsCall call,
  _SourceRequest request,
) {
  final normalized = normalizeVirtualPath(request.path);
  final mount = _mountFor(mounts, normalized);
  if (mount == null) {
    return null;
  }
  final mode = mount.binding.configuration.mode;
  if (mode == 'read-only') {
    return _failureReply(
      call.callId,
      _readOnlyFailure(request.path),
      existence: false,
    );
  }
  final relative = _relativeMountPath(normalized, mount.virtualPath);
  if (mode == 'overlay') {
    return _mutateOverlay(mount, call, request, relative);
  }

  return _mutateSource(mount, call, request, relative);
}

/// Mutates the overlay of the mount as the call asks.
Uint8List? _mutateOverlay(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String relative,
) {
  return switch (request.operation) {
    pb.OsCall_Call.mkdir => _mkdirOverlay(
      mount,
      call,
      relative,
      request.path,
    ),
    pb.OsCall_Call.unlink => _unlinkOverlay(
      mount,
      call,
      relative,
      request.path,
    ),
    pb.OsCall_Call.rmdir => _rmdirOverlay(
      mount,
      call,
      relative,
      request.path,
    ),
    _ => null,
  };
}

/// Mutates the source of the mount as the call asks.
Uint8List? _mutateSource(
  _SourceMount mount,
  pb.OsCall call,
  _SourceRequest request,
  String relative,
) {
  return switch (request.operation) {
    pb.OsCall_Call.mkdir => _createSourceDirectory(
      mount,
      call,
      relative,
      request.path,
    ),
    pb.OsCall_Call.unlink => _removeSourceFile(
      mount,
      call,
      relative,
      request.path,
    ),
    pb.OsCall_Call.rmdir => _removeSourceDirectory(
      mount,
      call,
      relative,
      request.path,
    ),
    _ => null,
  };
}

/// Creates the directory the call names in the source of the mount.
Uint8List? _createSourceDirectory(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
) {
  try {
    mount.lease.mutations.createDirectory(
      relative,
      parents: call.mkdir.parents,
      existOk: call.mkdir.existOk,
    );
  } on DirectoryMutationFailure catch (failure) {
    return _failureReply(
      call.callId,
      _mutationFailure(failure, path),
      existence: false,
    );
  }

  return _valueReply(call.callId, const MontyNone());
}

/// Removes the file the call names in the source of the mount.
Uint8List? _removeSourceFile(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
) {
  try {
    mount.lease.mutations.removeFile(relative);
  } on DirectoryMutationFailure catch (failure) {
    return _failureReply(
      call.callId,
      _mutationFailure(failure, path),
      existence: false,
    );
  }

  return _valueReply(call.callId, const MontyNone());
}

/// Removes the directory the call names in the source of the mount.
Uint8List? _removeSourceDirectory(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
) {
  try {
    mount.lease.mutations.removeDirectory(relative);
  } on DirectoryMutationFailure catch (failure) {
    return _failureReply(
      call.callId,
      _mutationFailure(failure, path),
      existence: false,
    );
  }

  return _valueReply(call.callId, const MontyNone());
}

/// The bytes and the count of the write the call carries, or null when the
/// call carries no write.
_WritePayload? _writePayload(pb.OsCall call, _SourceRequest request) {
  return switch (request.operation) {
    pb.OsCall_Call.writeText => _textPayload(call.writeText.data),
    pb.OsCall_Call.writeBytes => _bytePayload(call.writeBytes.data),
    pb.OsCall_Call.appendText => _textPayload(call.appendText.data),
    pb.OsCall_Call.appendBytes => _bytePayload(call.appendBytes.data),
    _ => null,
  };
}

/// The bytes and the count of a text write.
///
/// The text is written as UTF-8, and the count is the number of characters
/// the text holds.
_WritePayload _textPayload(String data) =>
    (bytes: utf8.encode(data), count: data.runes.length);

/// The bytes and the count of a byte write.
_WritePayload _bytePayload(List<int> data) => (bytes: data, count: data.length);

/// Writes the bytes of a payload to the file at [relative].
///
/// The file is published in one step, and the write budget is charged only
/// when the file was published.
Uint8List? _writeSourceFile(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
  _WritePayload payload,
) {
  try {
    mount.lease.mutations.replaceFile(relative, payload.bytes);
  } on DirectoryMutationFailure catch (failure) {
    return _failureReply(
      call.callId,
      _mutationFailure(failure, path),
      existence: false,
    );
  }
  mount.commitWriteBytes(payload.bytes.length);

  return _valueReply(call.callId, MontyInt(payload.count));
}

/// Persistent append admits combined storage before copying source contents.
Uint8List? _appendSourceFile(
  _SourceMount mount,
  pb.OsCall call,
  String relative,
  String path,
  _WritePayload payload,
) {
  final entry = mount.lease.lookup(relative);
  if (entry != null && entry.isDirectory) {
    return _failureReply(call.callId, _isADirectory(path), existence: false);
  }
  final combined = _SourceMountAppendBytes(
    mount.lease,
    relative,
    payload.bytes,
  );
  try {
    mount.lease.mutations.replaceFile(relative, combined);
  } on DirectoryMutationFailure catch (failure) {
    return _failureReply(
      call.callId,
      _mutationFailure(failure, path),
      existence: false,
    );
  }
  mount.commitWriteBytes(payload.bytes.length);

  return _valueReply(call.callId, MontyInt(payload.count));
}

/// The failure of a mutation the source refused.
MountFailure _mutationFailure(DirectoryMutationFailure failure, String path) {
  return switch (failure.kind) {
    DirectoryMutationKind.missingParent ||
    DirectoryMutationKind.missingEntry => _missingFile(path),
    DirectoryMutationKind.notADirectory ||
    DirectoryMutationKind.sourceNotADirectory => _notADirectory(path),
    DirectoryMutationKind.isDirectory => _isADirectory(path),
    DirectoryMutationKind.alreadyExists => _alreadyExists(path),
    DirectoryMutationKind.notEmpty => _notEmpty(path),
    DirectoryMutationKind.mountRoot => _mountRootFailure(path),
    DirectoryMutationKind.invalidArgument => _invalidArgument(path),
    DirectoryMutationKind.storageLimit => _storageFailure(failure.limit),
  };
}

/// The failure of a mutation a read-only mount refuses.
MountFailure _readOnlyFailure(String path) => MountFailure(
  excType: 'PermissionError',
  message: "[Errno 30] Read-only file system: '$path'",
  attributes: {
    'errno': const MontyInt(30),
    'strerror': const MontyString('Read-only file system'),
    'filename': MontyString(path),
  },
);

/// The failure of a write the budget of the mount refuses.
MountFailure _writeLimitFailure(int limit) => MountFailure(
  excType: 'OSError',
  message: 'disk write limit of ${_formatBytes(limit)} exceeded',
);

/// The failure of a mutation the storage of the source refuses.
MountFailure _storageFailure(int limit) => MountFailure(
  excType: 'MemoryError',
  message: 'directory source storage limit exceeded (limit: $limit bytes)',
);

/// The failure of a mutation of the root of a mount.
///
/// The root has no name inside the mount, so it is never removed.
MountFailure _mountRootFailure(String path) => MountFailure(
  excType: 'PermissionError',
  message: "[Errno 13] Permission denied: '$path'",
  attributes: {
    'errno': const MontyInt(13),
    'strerror': const MontyString('Permission denied'),
    'filename': MontyString(path),
  },
);

/// The failure of a mutation of a path that is already there.
MountFailure _alreadyExists(String path) => MountFailure(
  excType: 'FileExistsError',
  message: "[Errno 17] File exists: '$path'",
  attributes: {
    'errno': const MontyInt(17),
    'strerror': const MontyString('File exists'),
    'filename': MontyString(path),
  },
);

/// The failure of the removal of a directory that holds entries.
MountFailure _notEmpty(String path) => MountFailure(
  excType: 'OSError',
  message: "[Errno 39] Directory not empty: '$path'",
  attributes: {
    'errno': const MontyInt(39),
    'strerror': const MontyString('Directory not empty'),
    'filename': MontyString(path),
  },
);
