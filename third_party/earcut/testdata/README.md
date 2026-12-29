# earcut goldens

What earcut 0.4.13, the version mln-rs's `Cargo.lock` pins, triangulates as
`Earcut<f64>` with `u32` indices, the only instantiation mln-rs makes
(`crates/core/builtins/src/layers/tessellator.rs`). `lib_test.odin`
triangulates the same polygons with this package, reusing one instance and
one output across cases as the tessellator does, and compares every index
in order.

| File | What it holds | Test |
| --- | --- | --- |
| `cases.tsv` | Hand-written edge cases (`edge/...`): fewer than three points, degenerate, duplicate, collinear and self-intersecting rings, combs and spirals that force polygon splits, holes that touch, cross, share a vertex or leftmost point (slope ties, NaN slopes), Steiner and two-point holes, empty hole ranges, bad hole indices, NaN, infinite, signed-zero, huge and tiny coordinates, the z-order blocks of reflex vertices, the radix sort, the direct and indexed hole bridge searches with many holes, and rings of random grid points, stars and rings with holes of 18 to 21, 79 to 81, 160 and 161 vertices, either side of where the reflex vertices are indexed, then in blocks (those of 79 to 81 also with holes touching the outer ring or reaching far past its box, and serrated), and up to 20 holes whose leftmost x is NaN (past 20 the crate's stable sort can panic on their inconsistent order, which the Odin code does not follow). Then pseudo-random polygons (`random/...`, xorshift64): star rings with star holes on integer grids, rings of random points (self-intersecting), star rings with float coordinates, and star rings on coarse grids with 5 to 44 holes, whose bridge candidates tie. | `port__lib__edge_cases_triangulate_as_earcut`, `port__lib__random_polygons_triangulate_as_earcut` |
| `tiles.tsv` | The polygons of mln-rs's vector tiles (one path per distinct tile under `testdata/`, `crates/` and `tools/render-test/testdata/`), decoded and grouped as mln-rs does before it tessellates a fill (`decode_geometry` in `crates/core/engine/src/tile/mvt.rs`, `classify_rings` in `crates/core/style/src/feature/convert.rs`); per tile layer, the number of polygons, vertices and indices, and FNV-1a 64 hashes of the inputs and the outputs. | `port__lib__tile_polygons_triangulate_as_earcut` |

`cases.tsv` holds one `case` row (the name) per case, followed by its `data`
row (x and y of each vertex: a decimal integer, or `x` and the f64's bits in
hex), its `holes` row (the hole indices) and its `out` row (the triangle
indices, or `panic` where the crate panics; the Odin code then leaves the output
empty).

`tiles.tsv` hashes, per polygon in order, the vertex count (u64), each
coordinate's bits (u64), the hole count (u64) and each hole index (u32) into
`input_fnv`, and the index count (u64) and each index (u32) into `output_fnv`,
all little-endian. A mismatch names the tile and layer.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds without debug assertions or overflow checks, as mln-rs's release builds
do.

The files need making again when mln-rs moves to another earcut version, or mln-rs's vector tiles change.
