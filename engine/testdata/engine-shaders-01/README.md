`programs.txt` is what crates/core/engine/src/shaders declares, a line per item: the variants of `projection_variants`,
the values of `LayerCompositeBlendMode`, the names of `PROGRAMS` in order, and of the six programs of shaders/programs.rs
what they read (attributes, textures, uniform blocks with their members' offsets, defines) and their MSL (its length and
the FNV-1a hash of its text). `port__shaders__programs_match_rust` in render_pass_test.odin prints the same of the Odin code.

The oracle, the Rust program that wrote these files, is not in this tree.
