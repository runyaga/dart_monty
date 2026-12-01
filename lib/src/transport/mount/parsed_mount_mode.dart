part of 'source_mount_table.dart';

/// The mode of an open call, parsed into the action it takes.
///
/// The canonical spelling is the one the pinned reader answers the handle
/// with, and the flags are the ones its dispatch reads.
final class _ParsedMountMode {
  const _ParsedMountMode({
    required this.canonical,
    required this.action,
    required this.binary,
  });

  /// The canonical mode string, as the pinned reader spells it.
  final String canonical;

  /// The action the mode takes on the file it names.
  final _MountModeAction action;

  /// Whether the mode opens the file in binary form.
  final bool binary;

  /// Whether the mode reads the file it names.
  bool get readable => action == _MountModeAction.read;

  /// Whether the mode creates the file it names when it is missing.
  bool get creating => action != _MountModeAction.read;

  /// Whether the mode empties the file it names.
  bool get truncating => action == _MountModeAction.write;
}

/// The action an open mode takes on the file it names.
enum _MountModeAction {
  /// The mode reads the file, which has to be there.
  read,

  /// The mode empties the file, creating it when it is missing.
  write,

  /// The mode adds to the file, creating it when it is missing.
  append,
}

/// The mode of an open call, parsed, and the message that refuses it.
///
/// The refusal carries the message of the pinned mode parser, which the
/// package holds for every host that opens a file.
({_ParsedMountMode? mode, String? error}) _parseMountMode(String mode) {
  final parsed = parseFileMode(mode);
  final canonical = parsed.canonical;
  if (canonical == null) {
    return (mode: null, error: parsed.error ?? mode);
  }
  final action = switch (canonical) {
    'r' || 'rb' => _MountModeAction.read,
    'w' || 'wb' => _MountModeAction.write,
    _ => _MountModeAction.append,
  };

  return (
    mode: _ParsedMountMode(
      canonical: canonical,
      action: action,
      binary: canonical.endsWith('b'),
    ),
    error: null,
  );
}
