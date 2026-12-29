# storage_compression

`decompress.tsv`: what mln_engine's `storage::compression::decompress` (flate2 1.1.11 with zlib-rs) answers for whole,
truncated, damaged and concatenated zlib and gzip streams, one per line: the input in hex, `ok` or `err`, and the output
in hex or the error's text.

Written by a Rust program that compiles the Rust module itself.
