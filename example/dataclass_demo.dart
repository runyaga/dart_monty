// Entry point forwarding to example/core/10_dataclasses.dart.
// Read that file for the Python class definitions and the Dart registry that
// builds User and Order objects from the instances.
// It feeds Python code to a session. feedRun returns the value of the last
// expression as a MontyValue, and a class instance arrives as MontyClassProxy.
// Docs: https://runyaga.github.io/dart_monty/concepts/host-objects.html
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Run from the package directory: dart run example/dataclass_demo.dart
import 'core/10_dataclasses.dart' as example;

Future<void> main() => example.main();
