# pmtiles writer goldens

What pmtiles 0.28.1's writer, the version mln-rs's `Cargo.lock` pins (with
the `write` feature bench-snapshot enables: twox-hash 2.1.5, gzip through
flate2 1.1.11 on zlib-rs 0.6.8), writes for deterministic tile sets. The
tests in `golden_writer_test.odin` replay each input through this package
and compare the results with these.

| File | What it holds |
| --- | --- |
| `hashes.tsv` | `XxHash3_128::oneshot`, the hash the writer deduplicates tiles by, over generated inputs of each XXH3 size class and its edges: the input's length, then the hash as 32 hex digits. Input byte `i` of length `n` is the low byte of the `i`th SplitMix64 number from the state `n * 0x100 + 0xABC`. |
| `cases.tsv` | One writer case per line: its name; the tile type; the `tile_compression` and `internal_compression` the builder sets (`-` for none); `1` if it sets the zooms, bounds, center and metadata; the tile set's seed, tile count, order, id stride, content pool, empty-tile period and filler length; the FNV-1a 64 of the generated tile sequence (each tile's id and length as little-endian `u64`s, then its bytes); and the result, `ok` or `err`, the step that failed and the error's `Display` text. |
| `archives/` | The archive of each `ok` case. |

The generator (`tiles` in the oracle, `tiles_of` in the test) draws the tile ids
in order, with pairs swapped, or with pairs swapped and now and then an id
repeated; contents from a small pool, as runs of the previous content, or
unique; and empty tiles at a fixed period. The cases cover every tile type, no
compression and gzip for tiles and for directories, unclustered input, repeated
tile ids, runs, deduplication, leaf directories with and without gzip, empty
archives and archives of only empty tiles, and the compressions the writer
cannot write failing at `create` or at the first tile.

The test writes each case with this package and compares, through this
package's reader, the header's settings and counts, the metadata, and each
tile entry's id, run, which earlier entry shares its content, and its
decompressed tile. Where no deflate stream reaches the archive (directories
uncompressed, and tiles uncompressed or none written), it must also equal the
crate's archive byte for byte; elsewhere this package's gzip, from
core:compress/deflate, differs from zlib-rs's, and so do the sizes and
offsets that follow from it.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another pmtiles, twox-hash or
flate2 version.
