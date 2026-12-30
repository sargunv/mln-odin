# The calls of the conformance cases

`cases.txt` holds every call that each case of `crates/core/builtins/src/conformance.rs` and of its `cases.rs` and
`terrain.rs` makes on its `Gpu`, and what the call returned. `conformance_cases_test.odin` replays it: a backend without
a device that checks the calls and answers as Rust's did, and that a case notices each answer changed.

A case starts with `@ <name> <offset alignment> <clip depth> <framebuffer origin> <stencil clear> <binds vertex buffers>
-> <outcome>`, the `Caps` it ran with and `ok`, or `panic` and the first line of the message that Rust's panicked with.
Each line after it is `<backend> <call> -> <answer>`: `ok`, an id (`b` buffer, `t` texture, `s` sampler, `sh` shader,
`p` pipeline, `bg` bindings, `g` geometry, `rb` readback, numbered as made), a compile job, `true` or `false`, `err
<variant>`, `none` for a readback that isn't done or no job, or `px` and runs of texels, `<count>*<rgba>`. Bytes that a
call uploads are their length and FNV-1a hash. A `watched` line after texels lists the ranges of their bytes that Rust's
case looks at: inverting one of these bytes makes it fail, and no other does. The texels of `terrain_heights`, the bits
of heights that may differ a little, have none. `job<n> ran -> ok` and `job<n> dropped -> ok` come after the last call
that the case made before that job ended, and `import` is what `imported_textures` calls of its caller.

The oracle, the Rust program that wrote these files, runs the Rust cases on Metal, in a debug build, as the destroys of
resources in use are refused only there. It needs a Metal device.

The oracle stands in for what Metal lacks, so that every case runs to its end: `topologies_all` draws triangle fans and
line loops as triangles and line strips, `wall_quads` compiles its program from the instanced walls' MSL,
`stencil_cleared_in_pass_command` clears the stencil by drawing, and `pulled_walls_unbound` refuses bindings of vertex
buffers. Metal prepares shaders alone: `prepared_shaders_none` runs on a backend that returns no job,
`prepared_shaders_pipelines` on one that returns a job for a pipeline too, and the two `untold` on ones that return jobs
that `prepares_shaders` or `prepares_pipelines` denies, which Rust's case refuses. `depth_compare_gl` runs with OpenGL's
clip space on Metal, so its last check fails in Rust, too. A readback that isn't waited for is never done. `msaa_resolve` ran
on a backend with one sample alone, where it makes no call.

With the argument `programs` the oracle prints the text of `RUST_PROGRAMS` in `conformance_cases_test.odin`.
