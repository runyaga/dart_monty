# Limitations

dart_monty runs upstream Monty 1.6.0, so sandbox code has upstream Monty's Python subset. Upstream documents that subset in its [limitations section](https://github.com/pydantic/monty/tree/v1.6.0/docs/limitations): an overview, then one page per builtin, module or construct. Behaviour missing from those pages matches CPython 3.14.

[Upstream differences](upstream-divergences.md) lists where dart_monty itself differs from upstream Monty.

## Type checking

| Setting and code | Limitation |
|---|---|
| `typeCheck: true` with a function that declares `global` for a name assigned by the module after the function definition | The code runs, and the next type-checked feed in the session panics the worker. Upstream Monty 1.6.0 does the same with `ty_python_semantic` 0.0.14. |
