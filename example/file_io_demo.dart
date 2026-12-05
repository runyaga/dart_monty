// Entry point forwarding to example/core/14_file_io.dart.
// Read that file for the Python code and the OSAccess setup. Its OSAccess
// holds the supplied MemoryFile entries and their parent directories, and
// reads no host files. feedRun returns the value of the last expression as a
// MontyValue, or MontyNone() when the code ends in a statement.
// Docs: https://runyaga.github.io/dart_monty/api/filesystem-and-os.html#read-write-and-append
// Setup: https://runyaga.github.io/dart_monty/getting-started/dart.html
// Run from the package directory: dart run example/file_io_demo.dart
import 'core/14_file_io.dart' as example;

Future<void> main() => example.main();
