# Contribution rules

Use public issues and pull requests for bug reports and proposed patches.
Release exports supply the reviewed package tree. Accepted patches return
through the development source and its release checks.

Run `dart pub get`, `bash tool/resolve_packages.sh`,
`dart analyze --fatal-infos` and `dart test` from the repository root.
Build native workers with `bash tool/build_worker.sh`.
Flutter checks are optional.

Preserve upstream notices, explain lint suppressions and keep public exports
in `tool/export-golden.txt`. Stage explicit paths. Commits contain no
attribution trailers. Pull requests merge by squash.
