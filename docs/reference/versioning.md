# Package versioning

`dart_monty` does not use semantic versioning. The version identifies
the pinned upstream Monty release and this package's fixes for that pin.
Upstream release 1.N.0 maps to package version 0.1N0.P, where P counts
this package's releases for that pin. A two-digit upstream
component requires an owner decision on the mapping. The package release
checks verify this mapping. See the package
[`pubspec.yaml`](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/pubspec.yaml)
for the package version and the generated documentation banner for the
upstream pin.

Any release can contain a breaking change. Applications should pin a package
version and read the [changelog](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/CHANGELOG.md) before upgrading.
Code written against 0.120.x or earlier follows the
[0.130.0 migration guide](https://github.com/runyaga/dart_monty/blob/v0.130.0/docs/user/migrating-to-0.130.md).

## Worker protocol compatibility

The driver speaks protocol 7 and requires a minimum worker protocol of 7.
Protocol 6 workers are refused. In-process bindings must report exactly 7.
See [worker protocol](../concepts/security.md#worker-protocol).

## Dump compatibility

A dump stores interpreter state in upstream's format. Compatibility depends
on its payload as well as its declared version.

Upstream 1.2.0 and 1.3.0 both use dump version 13. A dump from 1.2.0
restores on 1.3.0. A 1.3.0 dump containing a `functools.lru_cache` wrapper
fails to load on 1.2.0 because that decoder lacks the wrapper payload.
The failure is a payload decode error despite the matching dump version.

The worker writes dump version 15 and accepts versions 13 through 15, including
version 14 dumps. Payload decoding can still fail.

Keep the producer version with persisted state and validate compatibility
before changing the restoring runtime. See
[snapshots](../concepts/snapshots.md#persist-and-restore-state)
for trusted-byte handling,
[restore host bindings](../api/suspend-and-resume.md#restore-host-bindings),
and
[restore under destination limits](../api/suspend-and-resume.md#restore-under-destination-limits).
