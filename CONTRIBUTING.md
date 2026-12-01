# Contributing

Report bugs and propose changes through
[public issues](https://github.com/runyaga/dart_monty/issues) and pull requests.
Accepted patches enter the development source and its full test suite before
the next release export. The public repository keeps its existing history.

## Package checks

```sh
dart pub get
bash tool/resolve_packages.sh
dart analyze --fatal-infos
dart format --output=none --set-exit-if-changed lib hook example test
bash tool/build_worker.sh
dart test
```

The Rust toolchain is pinned in `native/rust-toolchain.toml`. Browser builds
use `bash tool/build_worker_wasm.sh`. Runtime assets are built under
`lib/assets/`. Each example resolves its own dependencies. Flutter is optional.

## Releases

A reviewed release export supplies the public package tree. Public CI and
Pages run after merge. Stable tags build and verify worker archives before
OIDC publication to pub.dev. Browser release assets are built and checked against provenance.
`release-source.json` records the source identity and export manifest digest.
It is excluded from the package archive.
