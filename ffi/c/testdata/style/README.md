What the Rust C API (ffi/c) answers for the cases of four `port__` tests:

- `expressions.txt`: `mln_style_expression_create()`, `_get_info()` and
  `_evaluate()`, one block of lines per case, read by
  `port__style_expression__answers_as_the_rust_api`.
- `checks.txt`: the status and message with which the functions of `style.h`,
  and the cluster functions of `query.h`, refuse their arguments without a map,
  as `<case>\t<status> <message>`. A case whose arguments are all valid is
  refused for its null map. Read by `port__style__refuses_as_the_rust_api` and
  `port__style__refuses_options_as_the_rust_api`.
- `session.txt`: commands and queries on one map, and from `static_map` on a
  second one that draws, in order. A line is the call, its arguments and its
  answer, split by tabs: the completion's status and its message or value, or
  `refused` and what the call itself returned. Read by
  `port__style__a_session_answers_as_the_rust_api`.

A script that calls the Rust library wrote these files. It needs a GPU for the
second map.
