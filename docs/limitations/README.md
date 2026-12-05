# Limitations

dart_monty runs upstream Monty 1.5.0, so sandbox code has upstream Monty's Python subset. Upstream documents that subset in its [limitations section](https://github.com/pydantic/monty/tree/v1.5.0/docs/limitations): an overview, then one page per builtin, module or construct. Behaviour missing from those pages matches CPython 3.14.

[Upstream differences](upstream-divergences.md) lists where dart_monty itself differs from upstream Monty.
