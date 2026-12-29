`covers.txt` holds which tiles mln-rs (crates/core/engine/src/offline/scan_cover.rs) covers for 2000 pseudorandom
geometries of every kind, in worlds that wrap and don't, with the whole world square valid and with a part of it: one
line per case, how many tiles and the FNV-1a hash of them, in order. offline_scan_cover_test.odin's
`port__offline__scan_cover__covers_what_rust_covers` makes the same geometries and compares.

The oracle is a Rust program that compiles scan_cover.rs as it is. It is optimized, as mln-rs
ships.
