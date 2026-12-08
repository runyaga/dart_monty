# Documentation

`dart_monty` runs restricted Python from Dart and Flutter on process workers,
browser workers and in-process FFI. A pool owns interpreter capacity and a
session keeps Python state across feeds.

<a class="md-button md-button--primary" href="demos/index.html"><img src="assets/demos-icon.png" alt="" width="24" height="24" style="vertical-align: middle; margin-right: 0.5em">Try the interactive demos</a>

Run Python in a browser worker.

This index lists every documentation page for readers. Agent-only pages under
`docs/llm/` are listed in `llms.txt`. The package version is in
[`pubspec.yaml`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/pubspec.yaml),
and the generated documentation banner names the upstream pin.

The package has one public API library and two opt-in libraries:
[`dart_monty.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/dart_monty.dart),
[`dart_monty_testing.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/dart_monty_testing.dart)
and
[`unsafe_callback_file.dart`](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/lib/unsafe_callback_file.dart).

## Getting started

- [Install the package](getting-started/install.md): Covers package installation and worker assets.
- [Run Python from Dart](getting-started/dart.md): Walks through execution, persistent state, host calls, memory files and error handling.
- [Configure execution](api/pools.md): Covers backends, pool capacity, independent callback work, checkout settings and pool closure.
- [Configure sessions and feeds](api/sessions.md): Covers inputs, result chaining, output capture, feed ordering, suspensions and session closure.
- [Type-check feeds](concepts/type-checking.md): Covers static stubs, diagnostics and per-feed overrides.
- [Choose execution boundaries](concepts/security.md): Explains worker isolation, pool capacity and execution limits.
- [Bound execution resources](concepts/resource-limits.md): Defines execution budgets, scope, OS defaults and FFI requirements.

## Running code

- [Validate and answer host calls](concepts/host-functions.md): Shows argument validation, callback results and Python exception delivery.
- [Run asynchronous host calls](concepts/async-host-calls.md): Explains returned futures, coroutines and manual settlement.
- [Expose an importable module](api/host-modules.md): Covers module registration, imports, calls and type stubs.
- [Bring your own classes](concepts/host-objects.md): Covers Python instance proxies and Dart object bindings.
- [Pass values and objects](concepts/values.md): Covers value conversion and printing.
- [Suspend and restore execution](api/suspend-and-resume.md): Shows manual execution, session dumps, restoration and durable workflow constraints.
- [Snapshots](concepts/snapshots.md): Defines snapshot kinds, resume rules, and persistence boundaries.
- [Handle execution failures](api/errors.md): Explains error types, diagnostics and session recovery.

## OS and files

- [Read and write memory files](api/filesystem-and-os.md): Covers memory files, OS handlers and directory mounts.
- [Filesystem access](concepts/filesystem.md): Explains mount modes, routing, working directories and file imports.

## Deployment

- [Provision and bundle native workers](reference/native-worker.md): Covers worker selection, verification, AOT builds and Flutter bundling.
- [Deploy to a supported platform](reference/deployment.md): Lists supported platforms, backend choices and deployment requirements.
- [Examples](reference/examples.md): Lists source files, run commands, platforms and subject guides.

## Testing and telemetry

- [Test host integration](api/testing.md): Shows fake-session results, callback assertions and test boundaries.
- [Connect telemetry](api/telemetry.md): Shows adapter installation, context propagation and worker record forwarding.

## Releases

- [Pin compatible versions](reference/versioning.md): Explains package and upstream versions and dump compatibility.

### Limitations

- [Python subset](limitations/README.md): Links upstream Monty's limitations for the pinned release.
- [Inspect upstream differences](limitations/upstream-divergences.md): Lists intentional differences recorded in source.
