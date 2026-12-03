# Package versioning

`dart_monty` does not use semantic versioning. The version identifies
the pinned upstream Monty release and this package's fixes for that pin.
Upstream 1.4.0 maps to package version 0.140.x. The package release checks
verify this mapping.

Any release can contain a breaking change. Applications should pin a package
version and read the [changelog](https://github.com/runyaga/dart_monty/blob/v0.140.0/CHANGELOG.md) before upgrading.
Code written against 0.120.x or earlier follows the
[0.130.0 migration guide](https://github.com/runyaga/dart_monty/blob/v0.130.0/docs/user/migrating-to-0.130.md).

## Dump compatibility

A dump stores interpreter state in upstream's format. Compatibility depends
on its payload as well as its declared version.

Upstream 1.2.0 and 1.3.0 both use dump version 13. A dump from 1.2.0
restores on 1.3.0. A 1.3.0 dump containing a `functools.lru_cache` wrapper
fails to load on 1.2.0 because that decoder lacks the wrapper payload.
The failure is a payload decode error despite the matching dump version.

Upstream 1.4.0 writes dump version 14 and accepts versions 13 and 14. Payload
decoding can still fail.

Keep the producer version with persisted state and validate compatibility
before changing the restoring runtime. See
[suspension and restoration](../user/suspend-and-restore.md) for trusted-byte
handling, host bindings, and destination limits.
