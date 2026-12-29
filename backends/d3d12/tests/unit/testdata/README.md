# The HLSL of every program's variants

`hlsl.txt` holds, for each program of Rust's
`mln_builtins::shaders::every_program` and of its plugins' layer types, what
`compose` of `crates/backends/d3d12/src/shaders/hlsl.rs` makes of the variants
that `crates/backends/d3d12/src/tests/dxil_test.rs` compiles, each once.
`port__shaders__hlsl__the_programs_hlsl_is_rusts` writes the same text:

- `program <name> draw-offsets=<whether its vertex stage reads them>`, then for
  each of its variants:
- `<projection> [<defines>] <vertex digest> <fragment digest>`

A digest is `<length>:<FNV-1a 64>`. The oracle is a Rust program that has
`hlsl.rs` as a module of its own, with the `hlsl` feature of `mln_gfx` and
`gpu-conformance` of `mln_builtins`. It registers the plugins, built with the
HLSL that they have on Windows, with a host that keeps their programs, as
`tools/plugin_programs` does.
