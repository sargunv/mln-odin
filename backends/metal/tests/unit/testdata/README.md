# What the MSL tests see of every program

`programs.txt` holds, for each program with MSL of Rust's `mln_builtins::shaders::every_program`, in its order, what the
helpers of `crates/backends/metal/src/shaders/msl_compile_test.rs` and `shader_table` of
`crates/backends/metal/src/gpu/shader.rs` make of it.
`port__shaders__msl_compile_test__the_programs_are_rusts` writes the same text.

- `program <name> msl=<length>:<FNV-1a of the composed MSL> fast_math=.. vertex=<function> fragment=<function>
  first=<first vertex buffer, or -> properties=<those the MSL reads from uniforms>`
- `layout declared|single`, the vertex descriptor of the declared and of the single-value formats: for each attribute
  `<location>:<MTLVertexFormat>:<offset>:<buffer>:<stride>:<MTLVertexStepFunction>`
- `variant <projection> defines=<names> table=<with a fragment function>|<without>`, first with no property as a
  uniform, then with all: a table is its bindings `<resource>:<index>:<vertex><fragment>` (`g` the global index, `b<id>`
  a buffer, `t<slot>` a texture, `s<slot>` a sampler), `;` and its reads, `b<id>:<minimum size>` or `t<slot>:<compares
  depth>`

The oracle, the Rust program that wrote these files, includes the crate's `shaders` module and copies the private
helpers verbatim.
