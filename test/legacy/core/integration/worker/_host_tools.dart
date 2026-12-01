import 'dart:io';

import 'package:path/path.dart' as p;

String get bashExecutable {
  if (!Platform.isWindows) return 'bash';
  final gitExecPath = _tryRun('git', ['--exec-path']);
  if (gitExecPath != null && gitExecPath.exitCode == 0) {
    final context = p.Context(style: p.Style.windows);
    var gitRoot = gitExecPath.stdout.toString().trim();
    for (var i = 0; i < 3; i++) {
      gitRoot = context.dirname(gitRoot);
    }
    final bash = File(context.join(gitRoot, 'bin', 'bash.exe'));
    if (bash.existsSync()) return bash.absolute.path;
  }
  final exepath = Platform.environment['EXEPATH'];
  if (exepath != null) {
    for (final candidate in ['$exepath\\bin\\bash.exe', '$exepath\\bash.exe']) {
      final bash = File(candidate);
      if (bash.existsSync()) return bash.absolute.path;
    }
  }
  return 'bash';
}

String get pythonExecutable => Platform.isWindows ? 'python' : 'python3';

ProcessResult? _tryRun(String executable, List<String> arguments) {
  try {
    return Process.runSync(executable, arguments);
  } on ProcessException {
    return null;
  }
}
