`collision_index.jsonl` is the corpus of recorded calls of `CollisionIndex`
(crates/core/engine/src/placement/index.rs, with grid.rs's `Grid` and `Shape`): one trace per line of the calls
that placement made on an index while Rust's render suite drew, each with its result. placement_index_test.odin
replays it.

README.md beside it has the record format.
