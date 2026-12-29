`subdivide_polygon_grid.jsonl` is the corpus of recorded calls of `subdivide_polygon_grid`
(crates/core/builtins/src/layers/subdivision.rs): polygons that the heatmap layer subdivided while Rust's render
suite drew, one call per line, each with the mesh that they make. layers_subdivision_test.odin replays it.

README.md beside it has the record format.
