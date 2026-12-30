What the line layer's Rust sources make of generated input that Rust's render suite doesn't draw, one case per line:

- `meshes.jsonl`: `add_line` (crates/core/builtins/src/layers/line/mesh.rs) of 423 lines and rings, among them ones of
  too few points, long ones, clipped ones with the distances of their source, and ones that turn back on themselves,
  in the records of `testdata/replay/line_add_line.jsonl`. One `LineScratch` meshes them all. `layers_line_mesh_test.odin` reads it.
- `dashes.jsonl`: `DashAtlas::add` of 128 dash arrays with each cap into an empty atlas, its entry, the atlas's size and
  the FNV-1a-64 hash of its texels, and `DashPatternTexture::new` of the array and another, its size and where both
  patterns are (width, height, y). Floats are given by their bits. `layers_line_dashes_test.odin` reads it.

The oracle, a Rust program, compiles those two sources, `line_turn.rs` and `layers/segments.rs` as they are;.
