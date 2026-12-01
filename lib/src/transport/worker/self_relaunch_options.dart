/// Defines test-only self-relaunch inputs.
library;

import 'package:dart_monty/src/transport/worker/self_relaunch.dart';
import 'package:meta/meta.dart';

/// Test-only inputs for self-relaunch selection and diagnosis.
@immutable
class SelfRelaunchOptions {
  /// Creates test-only inputs for self-relaunch selection and diagnosis.
  const SelfRelaunchOptions({
    // worker_locator_test.dart supplies the AOT selection input.
    // ignore: never-passed-parameters
    this.isAot = const bool.fromEnvironment('dart.vm.product'),
    // worker_locator_test.dart supplies the failure diagnosis.
    // ignore: never-passed-parameters
    this.diagnose,
  });

  /// Whether worker selection runs in an AOT executable.
  final bool isAot;

  /// Diagnoses why a self-relaunch cannot serve a worker.
  final SelfRelaunchStatus Function()? diagnose;
}
