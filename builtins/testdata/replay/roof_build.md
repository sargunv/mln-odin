`roof_build.jsonl` is the corpus of recorded calls of `build`
(crates/core/builtins/src/layers/fill_extrusion/roof/mod.rs): the roofs that the fill extrusion layer built while
Rust's render suite drew, one call per line, each with the roof that it made, if it made one.
layers_fill_extrusion_roof_test.odin replays it.

README.md beside it has the record format.
