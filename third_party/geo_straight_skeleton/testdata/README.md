# geo_straight_skeleton goldens

What geo-straight-skeleton 0.1.1, the version mln-rs's `Cargo.lock` pins,
computes for the calls mln-rs's fill-extrusion roofs make: `Skeleton::build`,
and `Skeleton::arcs` on its result. `lib_test.odin` builds every case with
`skeleton_build` and compares the result exactly: the same error (variant and
fields), or the same vertices bit for bit, the same faces, the same arcs and the same `same`.

`cases.tsv` holds one block per case; fields are separated by tabs, every f64
is the 16 lowercase hex digits of its bits, and lines starting with `#` are
comments:

- `case`, name: starts a case.
- `ring`, then x and y of every point: one input ring, in order (ring 0 is the
  outer ring). A case with no `ring` row has no rings.
- `ok`, vertex count, face count, arc count; then one `vertex` row (x, y,
  time) per `Skeleton::vertices` entry, one `face` row (`edge.0`, `edge.1`,
  the face's vertex indices separated by spaces) per `Skeleton::faces` entry,
  one `arc` row (a, b) per `Skeleton::arcs()` entry, all in order; and one
  `same` row, the private `Skeleton::same` separated by spaces (the oracles
  read it from the derived `Debug`).
- `error`, then Rust's `SkeletonError` variant name and its fields in
  declaration order: what `Skeleton::build` returned instead.
- `end`: ends the case.

| Cases named | What they hold | Test |
| --- | --- | --- |
| `spec/<test>[/<n>]` | Every input of the crate's `tests/spec.rs` (its specification table, invalid inputs, jittered ellipses, rings touching at a vertex). | `port__lib__spec_cases_match_the_crate` |
| `regressions/<test>[/<n>]` | Every input of the crate's `tests/regressions.rs`. | `port__lib__regression_cases_match_the_crate` |
| `edge/<what>` | Hand-written cases: empty and short rings, NaN and infinities (also in holes and closing points), duplicates (at the wrap, in holes), signed zeros, huge, tiny, subnormal and overflowing extents, slivers, figure-eights, collinear rings and points, holes that equal, touch, share an edge with or nest in other rings, exact ties. | `port__lib__edge_cases_match_the_crate` |
| `properties/<generator>/<n>` | Shapes from the generators of the crate's `tests/properties.rs` (rectilinear polyominoes with holes at four scales, road strips with and without collinear points, constant-width strips, near and touching holes, random star, grid and holed polygons), with fixed seeds. | `port__lib__generated_cases_match_the_crate` |
| `fixture/<test dir>/<n>/lonlat`, `.../tile` | Every polygon of the inline GeoJSON of mln-rs's render tests that mention roofs (`tools/render-test/testdata/mln-rs/tests/**`, `crates/plugins/projections/render-tests/tests/**`), once as longitude and latitude and once as integer zoom-17 tile coordinates (8192 units per tile, relative to the first point's tile): the fixtures' footprints, not the exact rings mln-rs passes. | `port__lib__roof_fixture_cases_match_the_crate` |
| `roof/<render test>/<n>` | The exact rings mln-rs passes: every distinct polygon its render suite builds a roof over, of any shape, relative to the polygon's own corner and without the points along a wall, as `roof/skeleton.rs` prepares it (the oracle ports its `mark_walls`). | `port__lib__roof_cases_match_the_crate` |

`kept.tsv` has the same format and holds cases of the generators that
`geo-straight-skeleton-engine-02/README.md` describes
(`port__lib__kept_cases_match_the_crate`):

| Cases named | What they hold |
| --- | --- |
| `input/<n>` | Small rings on a grid that try `input.rs`: duplicate and almost equal points, closing points, holes that touch, cross, nest or lie outside, non-finite and extreme coordinates. The first 300 of the generator, and later ones that alone caught a wrong line of the Odin code. |
| `shape/<n>` | Near-degenerate polygons that alone caught a wrong line of the Odin code. |
| `touch/<n>` | Triangular holes in a square whose tips lie less than, about or more than the duplicate tolerance apart, so that touch groups grow and merge in every order; `touch/chain/<n>` are longer chains. |
| `exact/<what>/<n>` | Points exactly the tolerance (1e-12 of the bounding box) apart: duplicates, touching tips, tips on edges, folds. |
| `sliver/<what>/<n>` | Triangles around the area tolerance whose points are not collinear, as outer ring and as holes. |

The goldens of the wavefront engine are in
`geo-straight-skeleton-engine-02/` (its README).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

Another wrote `kept.tsv`, over a copy of the crate with a mark in each branch.
The `roof/` cases are the roof calls that a third recorded while the render
suite drew.

The files need making again when mln-rs moves to another geo-straight-skeleton version or the
roof render tests change.
