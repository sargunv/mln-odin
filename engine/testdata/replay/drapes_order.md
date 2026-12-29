`drapes_order.jsonl` is the corpus of recorded calls of the ranking of `Drapes::choose` by `tile_distance_sq`
(crates/core/engine/src/render/terrain/drapes.rs): one call per line that terrain made while Rust's render suite
drew, with its result. render_terrain_drapes_test.odin replays it.

README.md beside it has the record format.
