# The WGSL of every program's variants

`shaders.txt` holds, for each program with WGSL of Rust's
`mln_builtins::shaders::every_program` and of its plugins' layer types, what
`mln_gfx::webgpu::specialize` makes of the variants that
`crates/backends/wgpu/src/tests/wgsl_compile_test.rs` compiles, each once.
`port__lib__the_shaders_are_rusts` writes the same text. A digest is
`<length>:<FNV-1a 64>`.

- `mipmaps render|compute <digest>`, the shaders that make mip levels
- `program <name>`, then for each of its variants:
- `<projection> [<defines>] <vertex digest> <fragment digest> index=<the bind group of globalIndex, or -> buffers=<group
  0> textures=<group 1>`, where a group is its bindings, `<binding>:<visibility>:<kind>`
- `immediate <vertex digest> <fragment digest>`, the variant's text where `globalIndex` is immediate data, for those that
  read it

The oracle is a Rust program that registers the plugins with a host which keeps their programs, as
`tools/plugin_programs` does, with the `wgsl` features of the crates and `gpu-conformance` of `mln_builtins`.
