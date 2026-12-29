`tile_cover.jsonl` is the corpus of recorded calls of `tile_cover`
(crates/core/engine/src/tile_store/tile_cover.rs): one call per line that a map made while Rust's render suite
drew, with its result. tile_store_tile_cover_test.odin replays it, but for its 7 cases in the national grid
(EPSG:27700), whose converter is the render test tool's (tools/render_test/national_grid.odin).

README.md beside it has the record format.
