`line_add_line.jsonl` is the corpus of recorded calls of `add_line`
(crates/core/builtins/src/layers/line/mesh.rs): lines that the line layer meshed while Rust's render suite drew,
one per line, each with the vertices, progress, path, indexes and segments that it makes in empty buffers.
layers_line_mesh_test.odin replays it.

README.md beside it has the record format.
