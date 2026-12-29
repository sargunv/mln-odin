# fast_hilbert goldens

What fast_hilbert 2.1.0, the version mln-rs's `Cargo.lock` pins, computes as
`xy2h::<u32>` and `h2xy::<u32>` (u32 coordinates, u64 index), the only
instantiation mln-rs reaches: pmtiles 0.28.1 converts its `TileId`s to and
from `TileCoord`s with them (`src/tile.rs`). `lib_test.odin` makes the same
calls with this package and compares every result exactly.

Lines starting with `#` are comments; fields are separated by tabs; numbers
are decimal unless said otherwise.

`cases.tsv` holds one row per call:

- `xy2h`, group, x, y, order, the index `xy2h` returns;
- `h2xy`, group, index, order, the x and y `h2xy` returns.

| Group | What it holds | Test |
| --- | --- | --- |
| `crate/order-4` | The crate's own `hilbert_and_rev` inputs: every index of order 4 and back. | both |
| `edge/axis`, `edge/diagonal`, `edge/mixed` | Coordinates at, below and above every power of two, `u32::MAX`, alternating bits, on either axis, on the diagonal and mixed, with orders 0, 1, 2, 3, 15, 16, 31, 32, 33, 64, 254 and 255 (only the order's parity matters to the crate). | `port__lib__xy2h_matches_fast_hilbert` |
| `edge/index` | Indices at, below and above every power of two, `u64::MAX`, alternating bits, with the same orders. | `port__lib__h2xy_matches_fast_hilbert` |
| `zoom/<z>` | For every zoom 1 to 31 that pmtiles reaches, at order = zoom: the grid's corners and centre and 32 pseudo-random (xorshift64) coordinates within it, and its first, last, middle and 32 pseudo-random indices. | both |
| `random` | 1000 pseudo-random coordinate pairs and indices over the whole width (indices shifted right by a random amount for every magnitude), each with a pseudo-random order. | both |
| `pmtiles/<file>` | Every tile id the directories of the engine's PMTiles fixtures (`crates/core/engine/testdata/test/fixtures/storage/pmtiles/`) address, converted to a tile coordinate and back as pmtiles does (`h2xy(id - PYRAMID_SIZE_BY_ZOOM[z], z)`, then `xy2h(x, y, z)`); zoom 0 needs no call. | both |
| `tiles/<z>-<x>-<y>` | Every tile mln-rs's tests serve under a `<z>-<x>-<y>.<ext>` name (under `testdata/`, `crates/` and `tools/`): its index (`xy2h(x, y, z)`) and back. | both |

`exhaustive.tsv` holds, per order 0 to 10, two FNV-1a 64 hashes in hex: of
`xy2h(x, y, order)` for x in 0..2^order (outer loop) and y in 0..2^order
(inner loop), each result as 8 little-endian bytes; and of `h2xy(h, order)`
for h in 0..4^order, x then y as 4 little-endian bytes each
(`port__lib__whole_grids_match_fast_hilbert`). Together they reach every
entry of both lookup tables.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds without debug assertions or overflow checks, as mln-rs's release builds
do.

The files need making again when mln-rs moves to another fast_hilbert version,
or mln-rs's PMTiles fixtures or named tiles change.
