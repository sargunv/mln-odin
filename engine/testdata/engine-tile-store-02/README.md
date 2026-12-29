`tile_lod.tsv`: what crates/core/engine/src/tile_store/tile_lod.rs computes for
400 random views and tiles, every number as the hexadecimal bits of its `f64`;
the first line names the columns. tile_store_tile_lod_test.odin compares the
port with it bit for bit. The oracle, the Rust program that wrote these files,
is not in this tree.
