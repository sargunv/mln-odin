# geo_index goldens

What geo-index 0.4.0, the version mln-rs's `Cargo.lock` pins, builds and
finds. `kdtree_trait_test.odin` and `rtree_trait_test.odin` build the same
trees with this package and compare, exactly, the FNV-1a 64 hash of each
finished buffer (the kdbush or flatbush bytes: header, sorted ids or indices,
coordinates or boxes) and the ids of every query, in the order the tree
returns them: the clustering's sums and ids follow that order.

| File | What it holds | Test |
| --- | --- | --- |
| `kdtree.tsv` | `KDTree<f64>` cases: the points of the clustering fixture `crates/core/builtins/testdata/supercluster/places.json` in the world square, queried as clustering does (`within` the cluster radius of every point at zooms 0, 3 and 8, `range` over each tile of zooms 0 to 2 with its buffer); hand-written edge points (signed zeros, duplicates, subnormals, ±1e300); pseudo-random points (uniform, on a small grid with many duplicates, all equal, on one line) from 0 to 70,000 points (u32 ids from 65,536), around node sizes and the Floyd-Rivest branch of the selection (over 601 points), with random `within` and `range` queries and queries that touch points exactly. A case of no points, which geo-index panics on, is marked `panic`; the Odin code gives an empty tree. | `port__kdtree__golden_cases` |
| `rtree.tsv` | `RTree<i32>` cases sorted with `HilbertSort`, as a tile's feature index builds them: pseudo-random boxes in tile coordinates from 0 to 20,000 boxes (u32 indices from 16,384 nodes) and node sizes 2 to 64, boxes of zero width (the Hilbert scale divides by zero), boxes of `i32` extremes (sums and extents wrap), and repeated boxes (ties in the Hilbert order); `RTree<f64>` cases of random boxes and of `data1_input.raw`; each with random `search` boxes and boxes that touch the items exactly. | `port__rtree__golden_cases` |
| `data1_input.raw`, `data1_flatbush_js.raw` | geo-index's own fixtures (`fixtures/` in the crate): 100 boxes as little-endian f64s, and the buffer the JavaScript flatbush library builds from them. | `port__rtree__trait__test__js__performs_bbox_search`, `port__test__integration__test_flatbush_js_test_data` |

Each case is a `case` row (`kd`, `r32` or `r64`, name, node size, item count,
buffer hash), its inputs (a `gen` row naming the generator's kind, seed and
parameter, or explicit `pt` / `box` rows), and its queries (`within`, `range`,
`search`, then the ids joined by `,`, `-` for none). An f64 is its 16 hex digit
bit pattern, an i32 its decimal value. The generator is xorshift64; the oracle's
doc comment defines each kind, and the tests regenerate the inputs.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds with overflow checks off, as mln-rs's release builds do: the Hilbert
sort's `i32` sums and extents wrap there.

The files need making again when mln-rs moves to another geo-index version or
Rust toolchain (the R-tree's tie order comes from the standard library's
`select_nth_unstable_by`).
