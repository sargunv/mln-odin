`tile.txt` holds what mln-rs's tile vocabulary (crates/core/engine/src/tile: tile_range.rs, tile_id.rs,
geometry_tile_data.rs, dem.rs, dem_data.rs) gave for pseudorandom inputs, one case a line: its kind, its inputs, `|` and
its results. Floats are the hexadecimal digits of their bits; a long result is an FNV-1a hash. The oracle's source says
what the fields of each kind are, and tile_geometry_tile_data_test.odin reads them.

The oracle, the Rust program that wrote these files, compiles those files as they are. It is optimized, as mln-rs
ships.
