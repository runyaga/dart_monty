part of 'host_answers.dart';

Iterable<String> _importCandidates(pb.OsCall_Import call) sync* {
  yield* _HostAnswersImports.candidates(call);
}

final class _HostAnswersImports {
  static Iterable<String> candidates(pb.OsCall_Import call) sync* {
    final components = call.module.split('.');
    if (!components.every(isValidIdentifier)) {
      return;
    }
    final dirs = call.searchPath
        .where((dir) => dir.startsWith('/') && !dir.contains('\x00'))
        .take(32);
    for (final directory in dirs) {
      final dir = directory.endsWith('/')
          ? directory.substring(0, directory.length - 1)
          : directory;
      final moduleName = components.lastOrNull;
      if (moduleName == null) continue;
      yield '$dir/$moduleName/__init__.py';
      yield '$dir/$moduleName.py';
    }
  }
}

sealed class _ModuleRead {
  const _ModuleRead();
}

final class _ModuleText extends _ModuleRead {
  const _ModuleText(this.source);
  final String source;
}

final class _ModuleMissing extends _ModuleRead {
  const _ModuleMissing();
}

final class _ModuleNotHandled extends _ModuleRead {
  const _ModuleNotHandled();
}

final class _ModuleError extends _ModuleRead {
  const _ModuleError(this.error);
  final pb.RaisedException error;
}

_ModuleRead _moduleException(pb.RaisedException error) =>
    switch (error.excType) {
      'FileNotFoundError' ||
      'NotADirectoryError' ||
      'IsADirectoryError' ||
      'PermissionError' => const _ModuleMissing(),
      _ => _ModuleError(error),
    };

_ModuleRead _moduleValue(Object? value) => switch (value) {
  String() => _ModuleText(value),
  MontyString(value: final text) => _ModuleText(text),
  _ => _ModuleError(
    raisedException(
      'RuntimeError',
      'invalid return type: Path.read_text for an import must return a str, '
          'not ${_rawTypeName(value)}',
      const {},
    ),
  ),
};

Future<_ModuleRead> _readImportOs(HostAnswers host, String candidate) async {
  final handler = host._os;
  if (handler == null) return const _ModuleNotHandled();
  try {
    final value = await _invoke3(
      host,
      handler,
      'Path.read_text',
      [_path(candidate)],
      _noKwargs,
    );

    return _moduleValue(value);
  } on OsCallNotHandledException {
    return const _ModuleNotHandled();
  } on Object catch (caught) {
    return _moduleException(raisedFrom(caught));
  }
}

_ModuleRead _readImportMounts(HostAnswers host, String candidate) {
  final mounted = host._mounts.route?.call(
    pb.OsCall(readText: candidate).writeToBuffer(),
  );
  if (mounted == null) return const _ModuleNotHandled();
  final reply = parseRustMessage(pb.ResumeCall(), mounted);
  final result = reply.result;

  return switch (result.whichKind()) {
    pb.ExtFunctionResult_Kind.returnValue => _moduleValue(
      ArenaReader(reply.values, hosts: host.objects.lookup)[result.returnValue],
    ),
    pb.ExtFunctionResult_Kind.error => _moduleException(result.error),
    pb.ExtFunctionResult_Kind.notFound => const _ModuleNotHandled(),
    _ => _ModuleError(
      raisedException(
        'RuntimeError',
        'Path.read_text for an import must be answered with a str',
        const {},
      ),
    ),
  };
}

Future<pb.ParentRequest> _findImportFile(
  HostAnswers host,
  int callId,
  pb.OsCall_Import call,
) async {
  for (final path in _importCandidates(call)) {
    final handled = await _readImportOs(host, path);
    final read = handled is _ModuleNotHandled
        ? _readImportMounts(host, path)
        : handled;
    switch (read) {
      case _ModuleText(:final source):
        return _resume(
          callId,
          pb.ExtFunctionResult(
            moduleFile: pb.ModuleFile(path: path, source: source),
          ),
        );
      case _ModuleError(:final error):
        return _resume(callId, pb.ExtFunctionResult(error: error));
      case _ModuleMissing() || _ModuleNotHandled():
        break;
    }
  }

  return _resume(callId, pb.ExtFunctionResult(notFound: 'import'));
}
