# symbol_leaves

`cases.txt`: what Rust's `pool.rs`, `alignment.rs`, `anchor.rs`, `check_max_angle.rs`, `anchors.rs`,
`placement/collision_feature.rs`, `instance.rs` and `bucket.rs` of `crates/core/builtins/src/layers/symbol`, included
unchanged, answer over drawn lines, labels, quads, symbols and runs, and over the buckets of `../symbol_bucket`. The
test `port__layers__symbol__leaves__match_rust` repeats every call and compares its text line by line. Written by a
Rust program (optimized, as mln-rs ships).

The inputs are not in the file: both sides draw them, in the same order, from splitmix64 seeded with 1. A float is the
hexadecimal digits of its bits, or `nan`; a hash is FNV-1a 64 of the bytes; any other number is decimal.
