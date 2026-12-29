# The GLSL ES of every program's variants

`glsl_es.txt` holds, for each program with GLSL ES of Rust's
`mln_builtins::shaders::every_program` and of its plugins' layer types, what
`compose` of `crates/backends/gl/src/shaders/shader_source.rs` makes of its
variants: in each projection, with every property per vertex, with every one
from its uniform, with each alone from its uniform, and with each of its
defines, each once.
`port__shaders__shader_source__the_programs_glsl_es_is_rusts` writes the same
text:

- `program <name>`, then for each of its variants:
- `<projection> [<defines>]`, and the digests of its vertex and fragment stage
  where the context binds one element of a storage buffer at multiples of 256
  bytes, packed windows of them at multiples of 256 bytes, and those at
  multiples of 16

A digest is `<length>:<FNV-1a 64>`. The oracle is a Rust program that has
`shaders/` and `enums.rs` of the crate as modules of its own, with the `glsl-es`
feature of `mln_gfx` and `gpu-conformance` of `mln_builtins`. It registers the
plugins with a host that keeps their programs, as `tools/plugin_programs` does.
