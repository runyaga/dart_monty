# Bring your own classes

A Python class instance reaches Dart as a `MontyClassProxy`. Its `classType`
is a `MontyClassTypeProxy` with `name` and `isDataclass`, and its `attrs` map
holds attribute values as `MontyValue` objects. Read those values directly
or use a registry keyed by class name to build Dart objects.
[Example 10](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/10_dataclasses.dart) reads a sandbox dataclass
and builds the matching Dart objects from their attributes.

Try it live: [AI agent sandbox](https://runyaga.github.io/dart_monty/demos/index.html).

A Dart object enters Python through `HostClass`, `ClassType` and
`ClassInstance`. `HostClass` describes the class name, fields, properties,
methods and optional `construct` callback. `ClassType` wraps that description,
and `ClassInstance` wraps a Dart object. Pass the wrappers through the
`inputs` parameter of `feedRun`.

The wrapper policies control exposure. `eagerAttrs` copies fields into the
sandbox, `lazyAttrs` reads members from Dart on demand, and `allowedMethods`
permits named method calls. The default policies expose nothing. Member
callbacks can return `MontyString`, `MontyInt` and other `MontyValue` objects.
Set `init: true` on `ClassType` to permit construction through `construct`.
Its `instancePolicies` govern the resulting instances.

[Example 20](https://github.com/runyaga/dart_monty/blob/v0.140.0/example/core/20_host_dataclasses.dart) exposes a name field,
reads age through a property, and allows Python to call a birthday method
that changes the Dart object. It also constructs an object from Python.
A returned host instance resolves to its sent `ClassInstance` wrapper,
and `dartValue` returns the wrapped Dart object with its identity intact.
