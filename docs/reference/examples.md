# Examples

The source links and paths in each entry cite the code behind its behaviour claims.
Run commands from `packages/dart_monty` in a repository checkout unless an
entry gives another directory.

Prepare dependencies with `dart pub get`. CLI examples use the native process
backend on desktop and server hosts unless an entry says no worker. See
[native worker provisioning](native-worker.md) and
[deployment platforms](deployment.md) for worker requirements and supported
OS and architecture combinations. These commands run the examples as supplied.

## Root examples

Dependencies: [example/pubspec.yaml](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/pubspec.yaml).

| Source | What it shows | Command | Platform | Subject |
| --- | --- | --- | --- | --- |
| [example.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/example.dart) | Evaluates an expression, retains globals, supplies inputs, answers a host call and catches a Python error. | `dart run example/example.dart` | Desktop/server process worker | [Explanation](../api/sessions.md) |
| [dataclass_demo.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/dataclass_demo.dart) | Calls the Python class decoding example in `core/10_dataclasses.dart`. | `dart run example/dataclass_demo.dart` | Desktop/server process worker | [Explanation](../concepts/host-objects.md) |
| [file_io_demo.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/file_io_demo.dart) | Calls the memory-file example in `core/14_file_io.dart`. | `dart run example/file_io_demo.dart` | Desktop/server process worker | [Explanation](../api/filesystem-and-os.md) |
| [session_memory.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/session_memory.dart) | Exposes `memory.get` and `memory.put` over a Dart map and reads a stored value in a later feed. | `dart run example/session_memory.dart` | Desktop/server process worker | [Explanation](../api/host-modules.md) |
| [type_check_demo.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/type_check_demo.dart) | Runs clean and rejected feeds with type stubs for a host function. | `dart run example/type_check_demo.dart` | Desktop/server process worker | [Explanation](../concepts/type-checking.md) |
| [weather.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/weather.dart) | Exposes a local `weather.temperature` host function and calls it from Python. | `dart run example/weather.dart` | Desktop/server process worker | [Explanation](../api/host-modules.md) |

## Core examples

Dependencies: [core/pubspec.yaml](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/pubspec.yaml).
The numbered files group examples by topic. The two files numbered `13`
cover different subjects.

| Source | What it shows | Command | Platform | Subject |
| --- | --- | --- | --- | --- |
| [01_one_shot.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/01_one_shot.dart) | Runs expressions, passes inputs and inspects returned values. | `dart run example/core/01_one_shot.dart` | Desktop/server process worker | [Explanation](../concepts/values.md) |
| [02_stateful.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/02_stateful.dart) | Retains globals across feeds, dumps an idle session and restores it into another checkout. | `dart run example/core/02_stateful.dart` | Desktop/server process worker | [Explanation](../api/sessions.md) |
| [03_externals_and_os.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/03_externals_and_os.dart) | Validates host-call arguments and supplies OS handlers and memory files. | `dart run example/core/03_externals_and_os.dart` | Desktop/server process worker | [Explanation](../concepts/host-functions.md) |
| [04_session.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/04_session.dart) | Drives host-call and OS-call suspensions, answers with an exception and uses `resumeAuto`. | `dart run example/core/04_session.dart` | Desktop/server process worker | [Explanation](../api/suspend-and-resume.md) |
| [05_suspend_and_restore.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/05_suspend_and_restore.dart) | Dumps an approval-call suspension, closes its session and resumes the dump in another checkout. | `dart run example/core/05_suspend_and_restore.dart` | Desktop/server process worker | [Explanation](../concepts/snapshots.md) |
| [06_futures_and_lookups.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/06_futures_and_lookups.dart) | Settles pending futures by call ID and answers undefined-name lookups. | `dart run example/core/06_futures_and_lookups.dart` | Desktop/server process worker | [Explanation](../concepts/async-host-calls.md) |
| [07_all_values.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/07_all_values.dart) | Constructs and inspects Python value wrappers and converts Dart values. | `dart run example/core/07_all_values.dart` | Desktop/server process worker | [Explanation](../concepts/values.md) |
| [08_all_errors.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/08_all_errors.dart) | Catches syntax, runtime and typing errors, then triggers a worker timeout. | `dart run example/core/08_all_errors.dart` | Desktop/server process worker | [Explanation](../api/errors.md) |
| [09_session_settings.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/09_session_settings.dart) | Configures `ResourceLimits` and `OsPolicy` for execution limits, a fixed clock, UTC, zero-duration sleep and seeded randomness. | `dart run example/core/09_session_settings.dart` | Desktop/server process worker | [Explanation](../concepts/resource-limits.md) |
| [10_dataclasses.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/10_dataclasses.dart) | Decodes Python class instances into Dart objects through a registry. | `dart run example/core/10_dataclasses.dart` | Desktop/server process worker | [Explanation](../concepts/host-objects.md) |
| [11_print_callback.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/11_print_callback.dart) | Captures Python output with callbacks, `CollectString` and `CollectStreams`. | `dart run example/core/11_print_callback.dart` | Desktop/server process worker | [Explanation](../api/sessions.md#capture-python-output) |
| [12_mount_dir.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/12_mount_dir.dart) | Reads a temporary host directory through a mount and checks that overlay writes end with the feed. | `dart run example/core/12_mount_dir.dart` | Desktop/server process worker | [Explanation](../concepts/filesystem.md) |
| [13_browser_mounts.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/13_browser_mounts.dart) | Mounts an in-memory directory source and checks read-only, overlay and read-write modes. | `dart run example/core/13_browser_mounts.dart` | Desktop/server process worker | [Explanation](../api/filesystem-and-os.md#in-memory-directory-sources) |
| [13_type_check.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/13_type_check.dart) | Checks feeds with type stubs and uses a per-feed type-check override. | `dart run example/core/13_type_check.dart` | Desktop/server process worker | [Explanation](../concepts/type-checking.md) |
| [14_file_io.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/14_file_io.dart) | Reads, writes and appends memory files through Python `open`, including binary data. | `dart run example/core/14_file_io.dart` | Desktop/server process worker | [Explanation](../api/filesystem-and-os.md) |
| [15_host_module.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/15_host_module.dart) | Registers a host module with values, functions and a nested module, then checks import and access rules. | `dart run example/core/15_host_module.dart` | Desktop/server process worker | [Explanation](../api/host-modules.md) |
| [16_step_debugger.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/16_step_debugger.dart) | Slices UTF-8 source at suspension byte offsets and drives name, function and future snapshots. | `dart run example/core/16_step_debugger.dart` | Desktop/server process worker | [Explanation](../api/suspend-and-resume.md#inspect-suspension-positions) |
| [17_restore_limits.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/17_restore_limits.dart) | Restores dumps into fresh checkouts and probes the resulting resource limits. | `dart run example/core/17_restore_limits.dart` | Desktop/server process worker | [Explanation](../api/suspend-and-resume.md#restore-under-destination-limits) |
| [18_durable_agent.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/18_durable_agent.dart) | Writes an approval checkpoint and journal, then restores the workflow in a later host process. | `dart run example/core/18_durable_agent.dart` | Desktop/server process worker | [Explanation](../api/suspend-and-resume.md#persist-a-workflow-across-process-restarts) |
| [19_browser_directory_source.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/19_browser_directory_source.dart) | Builds an in-memory directory tree, prints its files and directories, and closes the source. | `dart run example/core/19_browser_directory_source.dart` | Dart VM or browser, no worker | [Explanation](../api/filesystem-and-os.md#in-memory-directory-sources) |
| [20_host_dataclasses.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/20_host_dataclasses.dart) | Exposes Dart fields, methods and constructors through host class bindings. | `dart run example/core/20_host_dataclasses.dart` | Desktop/server process worker | [Explanation](../concepts/host-objects.md) |
| [example.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/core/example.dart) | Combines inputs, host functions, persistent globals and memory files, and handles worker self-relaunch. | `dart run example/core/example.dart` | Desktop/server process worker | [Explanation](../api/sessions.md) |

`12_mount_dir.dart` needs the native mount service and prints a skip message
when it is unavailable. `13_browser_mounts.dart` uses in-memory storage, but
its command still starts a native process worker. `19_browser_directory_source.dart`
uses Dart storage alone. Its browser platform entry describes the code, while
its listed command runs on the Dart VM.

## Native example

Dependencies: [native/pubspec.yaml](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/native/pubspec.yaml).

| Source | What it shows | Command and directory | Platform | Subject |
| --- | --- | --- | --- | --- |
| [native/bin/main.dart](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/native/bin/main.dart) | Sets a Python global and evaluates `value + 2` in the same session. | From `example/native`: `dart run bin/main.dart` | Desktop/server process worker | [Session state](../api/sessions.md) |
| [native/run.sh](https://github.com/runyaga/dart_monty/blob/v0.160.0-rc.1/example/native/run.sh) | Runs `native/bin/main.dart` and `type_check_demo.dart`. | `bash example/native/run.sh` | Desktop/server process worker | [Type checking](../concepts/type-checking.md) |

## Browser examples

Dependencies: `example/web/pubspec.yaml`.
Run `bash example/web/run.sh` from the package directory for every entry below.
`example/web/run.sh`
compiles all `web/bin` entry points, copies worker assets and compatibility
fixtures into `web/web`, and serves them at `http://localhost:8088/`.
Open the listed page after the server starts.

Every entry uses a browser Web Worker. See
[browser deployment](deployment.md#browser-worker-on-web) for browser and
compilation targets.

| Source | What it shows | Local page after the runner starts | Subject |
| --- | --- | --- | --- |
| `example/web/bin/home_demo.dart` | Runs an expression and a multi-session checkout and snapshot benchmark. | `http://localhost:8088/index.html` | [Explanation](../api/pools.md) |
| `example/web/bin/agent_demo.dart` | Drives approval suspensions and exposes host classes and modules with type stubs. | `http://localhost:8088/agent.html` | [Explanation](../concepts/host-objects.md) |
| `example/web/bin/ladder_showcase.dart` | Runs Python compatibility fixtures and reports their result statuses. | `http://localhost:8088/ladder.html` | |
| `example/web/bin/sandbox_demo.dart` | Runs code under configurable resource limits and submits parallel pool work. | `http://localhost:8088/sandbox.html` | [Explanation](../concepts/resource-limits.md) |
| `example/web/bin/snapshots_demo.dart` | Dumps idle sessions, imports and exports checkpoints, and compares restored branches. | `http://localhost:8088/snapshots.html` | [Explanation](../concepts/snapshots.md) |
| `example/web/bin/vfs_demo.dart` | Serves memory files, registers host modules and runs scripts in child sessions. | `http://localhost:8088/vfs.html` | [Explanation](../api/filesystem-and-os.md) |
| `example/web/bin/visualizer.dart` | Steps sorting code through `yield_state` calls and dumps and restores a suspended call. | `http://localhost:8088/visualizer.html` | [Explanation](../api/suspend-and-resume.md) |

The HTML controls and Python presets live in
`example/web/web`.
Shared support code provides pool creation in `example/web/lib/demo_pool.dart`,
JSON and value conversion in `example/web/lib/demo_bridge.dart`, readiness
signals in `example/web/lib/demo_ready.dart` and memory-file state in
`example/web/lib/demo_vfs.dart`.
These support files run through the browser entry points above.
