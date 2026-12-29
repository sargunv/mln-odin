# pmtiles goldens

What pmtiles 0.28.1, the version mln-rs's `Cargo.lock` pins (without default
features, its gzip through flate2 1.1.11 on zlib-rs 0.6.8), returns for the
inputs below. The tests in `golden_test.odin` replay each input through this
package and compare the results with these, exactly.

| File | What it holds |
| --- | --- |
| `headers.tsv` | `Header::try_from_bytes`, one input per line: its name, its bytes in hex (`-` for none), then `ok` and the header's fields, or `err` and the error's `Display` text. The fields are the getters' and public fields' values in declaration order: counts with 0 for `None`, compressions and tile type by their Rust names, coordinates as the bits of their `f64` in hex. |
| `directories.tsv` | `dir` lines: `Directory::try_from` over a decompressed directory (name, bytes in hex, then `ok`, its `Debug` text and `get_approx_byte_size`, or `err` and the error). `find` lines after an `ok` directory: `find_tile_id` for a tile id, as `none` or `tile_id,offset,length,run_length`. |
| `tiles.tsv` | `coord` lines: `TileCoord::new(z, x, y)` and the coordinate's `TileId`. `id` lines: `TileId::new(id)` and its `TileCoord` and `u64`. |
| `reader.tsv` | `open` lines: `PmTilesReader::new_with_path` and the header it read. The archive is `crate:<path in mln-rs>`, `testdata:<path in this directory>`, or a path that does not open: `missing:` a missing file, `testdata:archives` a directory, `nul:` a name with a NUL byte (`<NUL>`). `tile` lines after an `ok` archive: a tile id, then `get_tile` and `get_tile_decompressed`, each `none`, `err:<text>`, or `<length>:<FNV-1a 64 of the bytes in hex>`. |
| `gzip-cases.tsv` | Which gzip input each tile id of `archives/gzip-cases.pmtiles` holds. |
| `archives/` | The archives the oracle made for `reader.tsv`. |

The archives are the PMTiles fixtures of `crates/core/engine`'s tests, and ones
the oracle writes by hand: every directory and tile compression; gzip members
with every optional header field, header CRCs, reserved flags, fields of 65535
and 65536 bytes, every truncation, corrupt blocks, wrong trailers, trailing
bytes and second members, bit flips and random bodies; root directories in bad
gzip; chains of 1 to 8 leaf directories, a leaf that lists itself and leaves
with gaps between them; equal tile ids, long runs and 3000 entries; header
sections that overflow, point outside the file or past the initial bytes, and
truncated files; and files that are not archives. The header and directory
inputs add every byte value for the compression and tile type, prefixes, other
magic numbers, extreme values, the crate's own test cases, and random and
mutated bytes from fixed seeds.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another pmtiles or flate2
version, or a fixture archive changes. The OS error texts in `reader.tsv` are
macOS's.
