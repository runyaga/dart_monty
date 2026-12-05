# Monty Sandbox Prompt Rules

Include these rules in prompts that request Python for a Monty runtime.
The application supplies host-function names and parameter shapes in the
prompt. Host callbacks validate positional and keyword arguments.

## Core Rules

1. The last expression is the return value.
2. Call only host functions exposed by the application, with the documented
   parameter names and value kinds.
3. Use `=` for assignment. Do not use `:=`.
4. Write top-level code. Do not define `main()` or use top-level `return`.
5. Use `print()` for progress output. The runtime captures it separately from
   the result.
6. Use dictionary indexing such as `item["name"]`, not attribute access.
7. Use f-strings or concatenation for formatted strings. Do not use `%`
   string formatting.
8. Write assignments separately. Do not use chained assignment.
9. `eval()`, `exec()`, and `locals()` are supported. Do not use `globals()`.

## Monty Sandbox Limitations

Monty runs restricted Python rather than full CPython. Host functions expose
application capabilities. Register an `OsHandler` or `OSAccess` when Python
needs supported OS operations such as `pathlib.Path` access.

### Available standard library

The supported module set belongs to `dart_monty`. Consult its current
runtime source before promising a module to generated code.

### Error Handling

Avoid bare `except` and `except Exception: pass`. Catch a specific Python
exception when code can recover. Let other failures propagate to the Dart
caller.

```python
try:
    item = lookup(key="primary")
except KeyError:
    item = None

item
```

Generated code should rely only on failures documented by the application.
[Host dispatch](https://github.com/runyaga/dart_monty/blob/v0.150.0-rc.2/lib/src/core/host_answers.dart)
defines error translation.

## Filesystem

`pathlib.Path` operations require a matching mount or an OS handler that
accepts the operation. Host functions remain the application boundary for network and
host-system access. Look in core's public `OSAccess` declaration for the
in-memory handler.
