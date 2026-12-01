part of 'self_relaunch.dart';

/// Describes whether this executable can serve a self-relaunched worker.
sealed class SelfRelaunchStatus {
  const SelfRelaunchStatus._();
}

/// Reports that the worker library is present and its entry point resolves.
// self_relaunch_test.dart:_testDiagnosticFormatting and
// self_relaunch_availability_test.dart name this status to build it.
// ignore: unnecessarily-public-code
final class SelfRelaunchReady extends SelfRelaunchStatus {
  /// Creates a ready self-relaunch diagnosis.
  // self_relaunch_test.dart:_testDiagnosticFormatting builds every status.
  // ignore: unnecessarily-public-code
  const SelfRelaunchReady() : super._();
}

/// Reports an isolate with self-relaunch unarmed.
// self_relaunch_test.dart:_testDiagnosticFormatting builds every status.
// ignore: unnecessarily-public-code
final class SelfRelaunchNotArmed extends SelfRelaunchStatus {
  /// Creates an unarmed self-relaunch diagnosis.
  // self_relaunch_test.dart:_testDiagnosticFormatting builds every status.
  // ignore: unnecessarily-public-code
  const SelfRelaunchNotArmed() : super._();
}

/// Reports that the expected bundled worker library is absent.
// self_relaunch_test.dart:_testDiagnosticFormatting builds every status.
// ignore: unnecessarily-public-code
final class SelfRelaunchLibraryMissing extends SelfRelaunchStatus {
  /// Creates a missing-library diagnosis for [path].
  // self_relaunch_test.dart:_testDiagnosticFormatting builds every status.
  // ignore: unnecessarily-public-code
  const SelfRelaunchLibraryMissing(this.path) : super._();

  /// The expected worker library path.
  // self_relaunch_availability_test.dart:_testMissingLibrary reads the path.
  // ignore: unnecessarily-public-code
  final String path;
}

/// Reports that the expected worker library cannot resolve its entry point.
// self_relaunch_test.dart:_testDiagnosticFormatting builds every status.
// ignore: unnecessarily-public-code
final class SelfRelaunchLibraryUnloadable extends SelfRelaunchStatus {
  /// Creates an unloadable-library diagnosis for [path] and [error].
  // self_relaunch_test.dart:_testDiagnosticFormatting builds every status.
  // ignore: unnecessarily-public-code
  const SelfRelaunchLibraryUnloadable(this.path, this.error) : super._();

  /// The expected worker library path.
  // self_relaunch_availability_test.dart:_testUnloadableLibrary reads the path.
  final String path;

  /// The loader error produced while resolving the worker entry point.
  // self_relaunch_availability_test.dart:_testUnloadableLibrary reads it.
  // ignore: unnecessarily-public-code
  final String error;
}
