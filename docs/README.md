# Documentation

`dart_monty` runs restricted Python from Dart and Flutter on process workers,
browser workers and in-process FFI. A pool owns interpreter capacity and a
session keeps Python state across feeds.

<a class="md-button md-button--primary" href="demos/index.html">Try the interactive demos</a>

Run Python in a browser worker.

This index lists every documentation page for readers. Agent-only pages under
`docs/llm/` are listed in `llms.txt`. The pages describe dart_monty 0.140.0-rc.1,
which pins pydantic-monty 1.4.0.

The package has one public API library and two opt-in libraries:
[`dart_monty.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/lib/dart_monty.dart),
[`dart_monty_testing.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/lib/dart_monty_testing.dart)
and
[`unsafe_callback_file.dart`](https://github.com/runyaga/dart_monty/blob/v0.140.0-rc.1/lib/unsafe_callback_file.dart).

## Getting started

- [Install the package](user/install.md): Covers package installation and worker assets.
- [Migrate to 0.130.0](user/migrating-to-0.130.md): Maps runtime and core APIs to sessions, named parameters and host values.
- [Run Python from Dart](user/getting-started.md): Walks through execution, persistent state, host calls, memory files and error handling.
- [Configure execution](user/api-reference.md): Covers pool, session and feed settings, type checking and output capture.
- [Choose execution boundaries](reference/execution-model.md): Explains worker isolation, pool capacity and execution limits.

## Running code

- [Coordinate session work](deep-dives/session-concurrency.md): Explains feed ordering, suspended calls and session closure.
- [Validate and answer host calls](tutorials/host-functions-intro.md): Shows argument validation, callback results and Python exception delivery.
- [Run asynchronous host calls](deep-dives/async-matrix.md): Explains returned futures, coroutines and manual settlement.
- [Expose an importable module](reference/host-modules.md): Covers module registration, imports, calls and type stubs.
- [Pass inputs and run independent work](tutorials/inputs-and-sub-scripts.md): Shows input binding, result chaining and separate checkouts for child work.
- [Bring your own classes](user/host-classes.md): Covers sandbox dataclasses and Dart host objects.
- [Pass values and objects](user/values.md): Covers value conversion, Python instances and Dart host objects.
- [Suspend and restore execution](user/suspend-and-restore.md): Shows manual execution, session dumps, restoration and durable workflow constraints.
- [Handle execution failures](deep-dives/error-hierarchy.md): Explains error types, diagnostics and session recovery.

## OS and files

- [Read and write memory files](reference/os-access.md): Covers memory files, OS handlers, access policy and filesystem ownership.
- [Mount a directory source](reference/host-directory-mounts.md): Shows native and browser directory mounts, modes and resource lifetimes.

## Deployment

- [Provision and bundle native workers](native-worker.md): Covers worker selection, verification, AOT builds and Flutter bundling.
- [Deploy to a supported platform](user/deployment.md): Lists supported platforms, backend choices and deployment requirements.

## Testing and telemetry

- [Test host integration](reference/fake-session.md): Shows fake-session results, callback assertions and test boundaries.
- [Connect telemetry](reference/telemetry.md): Shows adapter installation, context propagation and worker record forwarding.

## Releases

- [Pin compatible versions](reference/versioning.md): Explains package and upstream versions and dump compatibility.
- [Inspect upstream differences](reference/upstream-divergences.md): Lists intentional differences recorded in source.
