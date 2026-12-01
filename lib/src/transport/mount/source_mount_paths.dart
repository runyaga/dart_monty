part of 'source_mount_table.dart';

/// The longest path a call may carry, in bytes.
const int _pathMax = 4096;

/// The longest path component a call may carry, in bytes.
const int _nameMax = 255;

/// The most components a call may carry.
const int _depthMax = 64;

/// The characters kept at each end of a path echoed into an error.
const int _errorPathEdge = 20;

/// The message CPython raises for a path with a null byte.
const String _nullByteMessage = 'embedded null byte';

/// The filesystem request one call carries.
///
/// The path is the one the call names first, the destination the second
/// path of a rename, the message the null byte of the operation raises and
/// the flag whether the call is an existence predicate.
typedef _SourceRequest = ({
  String path,
  String? destination,
  String nullMessage,
  bool existence,
  pb.OsCall_Call operation,
});

/// The path each filesystem operation reads from the call.
final Map<pb.OsCall_Call, String Function(pb.OsCall)> _operationPaths = {
  pb.OsCall_Call.exists: (call) => call.exists,
  pb.OsCall_Call.isFile: (call) => call.isFile,
  pb.OsCall_Call.isDir: (call) => call.isDir,
  pb.OsCall_Call.isSymlink: (call) => call.isSymlink,
  pb.OsCall_Call.readText: (call) => call.readText,
  pb.OsCall_Call.readBytes: (call) => call.readBytes,
  pb.OsCall_Call.stat: (call) => call.stat,
  pb.OsCall_Call.iterdir: (call) => call.iterdir,
  pb.OsCall_Call.resolve: (call) => call.resolve,
  pb.OsCall_Call.absolute: (call) => call.absolute,
  pb.OsCall_Call.unlink: (call) => call.unlink,
  pb.OsCall_Call.rmdir: (call) => call.rmdir,
  pb.OsCall_Call.writeText: (call) => call.writeText.path,
  pb.OsCall_Call.appendText: (call) => call.appendText.path,
  pb.OsCall_Call.writeBytes: (call) => call.writeBytes.path,
  pb.OsCall_Call.appendBytes: (call) => call.appendBytes.path,
  pb.OsCall_Call.open: (call) => call.open.path,
  pb.OsCall_Call.mkdir: (call) => call.mkdir.path,
  pb.OsCall_Call.scan: (call) => call.scan.path,
};

/// The null byte message of the operations that name their syscall.
///
/// The metadata operations name the syscall their `os` wrapper was about to
/// make, and the rest share the generic wording of `io.open`.
const Map<pb.OsCall_Call, String> _operationNullMessages = {
  pb.OsCall_Call.stat: 'stat: embedded null character in path',
  pb.OsCall_Call.iterdir: 'scandir: embedded null character in path',
  pb.OsCall_Call.scan: 'scandir: embedded null character in path',
  pb.OsCall_Call.resolve: 'lstat: embedded null character in path',
  pb.OsCall_Call.unlink: 'unlink: embedded null character in path',
  pb.OsCall_Call.rmdir: 'rmdir: embedded null character in path',
  pb.OsCall_Call.mkdir: 'mkdir: embedded null character in path',
};

/// The operations that answer whether a path exists.
const Set<pb.OsCall_Call> _existenceChecks = {
  pb.OsCall_Call.exists,
  pb.OsCall_Call.isFile,
  pb.OsCall_Call.isDir,
  pb.OsCall_Call.isSymlink,
};

/// Returns the request the call carries, or null when the call is not a
/// filesystem operation.
_SourceRequest? _sourceRequest(pb.OsCall call) {
  final operation = call.whichCall();
  if (operation == pb.OsCall_Call.rename) {
    return (
      path: call.rename.src,
      destination: call.rename.dst,
      nullMessage: 'rename: embedded null character in src',
      existence: false,
      operation: operation,
    );
  }
  final read = _operationPaths[operation];
  if (read == null) {
    return null;
  }

  return (
    path: read(call),
    destination: null,
    nullMessage: _operationNullMessages[operation] ?? _nullByteMessage,
    existence: _existenceChecks.contains(operation),
    operation: operation,
  );
}

/// Returns the failure the request's paths carry, or null when they are
/// usable.
///
/// The path of the call is measured first, and the destination of a rename
/// after it: the destination gets the same checks the source had, so an
/// unusable name is refused even when neither side is mounted.
MountFailure? _pathFailure(_SourceRequest request) {
  final failure = _rawPathFailure(
    request.path,
    nullMessage: request.nullMessage,
  );
  if (failure != null) {
    return failure;
  }
  final destination = request.destination;
  if (destination == null) {
    return null;
  }

  return _rawPathFailure(
    destination,
    nullMessage: 'rename: embedded null character in dst',
  );
}

/// Returns the failure the raw path carries, or null when it is usable.
///
/// The path is measured as it was sent: the length first, then the
/// components, then the depth, and the null byte last. A path that is both
/// too long and carries a null byte reports its length, as CPython does.
MountFailure? _rawPathFailure(String path, {required String nullMessage}) {
  final tooLong = _tooLongFailure(path);
  if (tooLong != null) {
    return tooLong;
  }
  if (path.contains('\u0000')) {
    return MountFailure(excType: 'ValueError', message: nullMessage);
  }

  return null;
}

/// Returns the failure of a path that is too long, or null.
///
/// The path is measured in UTF-8 bytes: the whole path against
/// [_pathMax], each of the first [_depthMax] components against
/// [_nameMax], and the count of the components against [_depthMax].
MountFailure? _tooLongFailure(String path) {
  final components = path.split('/');
  if (utf8.encode(path).length <= _pathMax &&
      components.length <= _depthMax &&
      !_hasLongComponent(components)) {
    return null;
  }
  final shown = _elidedPath(path);

  return MountFailure(
    excType: 'OSError',
    message: '[Errno 36] File name too long: ${pythonRepr(shown)}',
    attributes: {
      'errno': const MontyInt(36),
      'strerror': const MontyString('File name too long'),
      'filename': MontyString(shown),
    },
  );
}

/// Whether one of the first components of the path is too long.
///
/// The scan stops at the depth limit: a path with more components is
/// refused for its depth, and no check walks a hostile path whole.
bool _hasLongComponent(List<String> components) {
  for (final component in components.take(_depthMax)) {
    if (utf8.encode(component).length > _nameMax) {
      return true;
    }
  }

  return false;
}

/// Returns the path as an error shows it: the middle elided.
///
/// The first and the last [_errorPathEdge] characters stay, and the middle
/// becomes `…`. A path too short to elide stays as it is.
String _elidedPath(String path) {
  final characters = path.runes.toList();
  if (characters.length <= _errorPathEdge) {
    return path;
  }
  final head = String.fromCharCodes(characters.take(_errorPathEdge));
  final tail = String.fromCharCodes(
    characters.skip(characters.length - _errorPathEdge),
  );

  return '$head…$tail';
}

/// Returns the mount that serves the normalized path, or null.
///
/// The mount with the longest virtual path wins, and the path must start at
/// a component boundary: `/data` serves `/data/file` and not `/database`.
_SourceMount? _mountFor(List<_SourceMount> mounts, String normalizedPath) {
  for (final mount in mounts) {
    if (_pathMatchesMount(normalizedPath, mount.virtualPath)) {
      return mount;
    }
  }

  return null;
}

/// The mount-relative path of a normalized path under [virtualPath].
///
/// The mount root itself answers the empty path, and every other path
/// drops the mount's prefix and the separator that follows it.
String _relativeMountPath(String normalizedPath, String virtualPath) {
  if (virtualPath == '/') {
    return normalizedPath.length <= 1 ? '' : normalizedPath.substring(1);
  }
  if (normalizedPath == virtualPath) {
    return '';
  }

  return normalizedPath.substring(virtualPath.length + 1);
}

/// Whether the normalized path belongs to the mount at [virtualPath].
bool _pathMatchesMount(String normalizedPath, String virtualPath) {
  if (virtualPath == '/' || normalizedPath == virtualPath) {
    return true;
  }
  if (!normalizedPath.startsWith(virtualPath)) {
    return false;
  }

  return normalizedPath.codeUnitAt(virtualPath.length) == 0x2f;
}

/// The mounts the two sides of a rename name.
///
/// The sides are bound once, so the mount that answers the rename and the
/// mount that refuses it are one and the same.
typedef _RenameSides = ({_SourceMount? source, _SourceMount? target});

/// The mounts the two sides of a rename name.
///
/// The longest virtual path wins on both sides, as it wins for every other
/// call. A side no mount covers names no mount.
_RenameSides _renameSides(
  List<_SourceMount> mounts,
  String source,
  String destination,
) => (
  source: _mountFor(mounts, normalizeVirtualPath(source)),
  target: _mountFor(mounts, normalizeVirtualPath(destination)),
);

/// Mounted paths reject Windows separators and drive prefixes on every host.
// Upstream: crates/monty-fs/src/path_security.rs:102 at 9ccbaffd.
MountFailure? _mountedPathFailure(
  List<_SourceMount> mounts,
  _SourceRequest request,
) {
  for (final raw in [
    request.path,
    ?request.destination,
  ]) {
    final path = normalizeVirtualPath(raw);
    final mount = _mountFor(mounts, path);
    if (mount == null) continue;
    final relative = _relativeMountPath(path, mount.virtualPath);
    if (relative.contains(r'\') ||
        relative
            .split('/')
            .any((part) => RegExp('^[a-zA-Z]:').hasMatch(part))) {
      return MountFailure(
        excType: 'PermissionError',
        message: "[Errno 13] Permission denied: '$path'",
      );
    }
  }

  return null;
}

/// Raw validation precedes mounted path confinement.
MountFailure? _requestFailure(
  List<_SourceMount> mounts,
  _SourceRequest request,
) => _pathFailure(request) ?? _mountedPathFailure(mounts, request);
