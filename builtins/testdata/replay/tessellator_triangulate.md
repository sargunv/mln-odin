`tessellator_triangulate.jsonl` is the corpus of recorded calls of `Tessellator::triangulate`
(crates/core/builtins/src/layers/tessellator.rs): polygons that the layers triangulated while Rust's render suite
drew, one call per line, each with the triangles that they make. layers_tessellator_test.odin replays it.

README.md beside it has the record format.
