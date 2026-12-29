`subdivide_triangles.jsonl` is the corpus of recorded calls of `subdivide_triangles`
(crates/core/builtins/src/layers/subdivision.rs): triangles that the fill layer subdivided while Rust's render
suite drew, one call per line, each with the mesh and the sources that they make. layers_subdivision_test.odin
replays it.

README.md beside it has the record format.
