# i_overlay goldens

What i_overlay 9.5.0, the version mln-rs's `Cargo.lock` pins, computes for the
instantiation mln-rs reaches: the `i32` integer overlay (`Overlay<i32>`),
`IntClip::clip_path` on `Vec<IntShape<i32>>`, and
`SingleFloatOverlay::overlay` of `Vec<Vec<[f64; 2]>>` with `[[f64; 2]; 4]`.
`golden_test.odin` replays every row through this package and compares every
result exactly (floats bit for bit).

Written by a Rust program, for which the style's test GeoJSON
(`crates/core/style/testdata/geometry_data/multi_polygon_{1,2}.geojson`) gives
the `geojson/` cases.

Fields are separated by tabs; lines starting with `#` are comments. Integers
are decimal and every f64 is the 16 lowercase hex digits of its bits. Inside a
field, tokens are separated by single spaces:

- a contour or path is `<n> <x0> <y0> ... <x(n-1)> <y(n-1)>`;
- a contour list (a shape) is `<m>` followed by `m` contours;
- a shape list is `<k>` followed by `k` shapes;
- float paths and lists are the same with hex f64 coordinates;
- a result longer than 2048 characters is written as `fnv:<h>` instead, `h`
  the 16 hex digits of the 64-bit FNV-1a hash of its text.

Rules and fill rules are indices into Rust's declaration order: rules
`0` Subject, `1` Clip, `2` Intersect, `3` Union, `4` Difference,
`5` InverseDifference, `6` Xor; fill rules `0` EvenOdd, `1` NonZero,
`2` Positive, `3` Negative.

## overlay_int.txt

- `case <id> <subj> <clip>`: the subject and clip contour lists of the
  `overlay` rows that follow with the same id.
- `overlay <id> <solver> <clockwise> <rule> <fill> <result>`: a fresh
  `Overlay::new_custom` with the solver (`0` LIST, `1` TREE, `2` FRAG,
  `3` AUTO) and default options but `output_direction` (`1` Clockwise,
  `0` CounterClockwise), each subject then clip contour added with
  `add_path_iter`, and the shape list `overlay(rule, fill)` returns.

The cases are upstream's `tests/boolean/test_*.json` (its own fill rule with
every rule and solver, clockwise outer contours, as upstream runs them; the
other fill rules with the default options), seeded random polygons on small
grids (self-intersections, shared vertices, overlapping collinear edges),
touching and nested rectangles, tile polygons with holes clipped to a buffered
tile square, and 32 overlapping jittered rings past the solver's list-split,
list-fill and fragmentation segment counts (2,400, 9,000 and 36,000 points).
The `geojson/<file>/z<zoom>/<first|middle>/...` cases are the style tests'
polygons in vector tile coordinates (extent 8192, rounded and clamped to
`i16`) of the tile holding their first or middle point at zooms 0 to 12, run
as mln-rs runs its overlays with the AUTO solver: all rings as one subject
(`all`: Subject with EvenOdd and NonZero), clipped to the tile square
(`tile`: Intersect with EvenOdd and NonZero, Difference with NonZero), and
each polygon alone (`polygon<k>`: Subject and Intersect with EvenOdd).

## clip_path.txt

- `case <id> <shapes>`: the shape list of the `clip` rows that follow.
- `clip <id> <index> <fill> <clip rule> <path> <result>`: `clip_path` of the
  path by the shapes, the clip rule `0` {invert: false, boundary_included:
  false}, `1` {false, true}, `2` {true, false}, `3` {true, true}; the result
  is a path list (`<k>` followed by `k` paths).

The cases are upstream's `tests/string/test_*.json` (the body as one shape,
each string path clipped by itself), seeded random shapes and paths on small
grids, and tile lines clipped by tile polygons.

## overlay_float.txt

- `case <id> <subj> <clip>`: the subject's float paths and the clip's four
  corners of the `float` rows that follow.
- `float <id> <rule> <fill> <result>`: `subj.overlay(&clip, rule, fill)`, a
  float shape list.

The cases are the crate's doc example and seeded jittered rings with holes and
overlapping rings, at scales from `0.001` to `1e6`, clipped to a rectangle as
the offline scan cover clips world polygons (Intersect with NonZero; every
fourth case runs every rule with EvenOdd and NonZero). The
`geojson/<file>/polygon<k>/...` cases are the style tests' polygons in world
coordinates clipped to the whole world, its west or north part, and a band
wider than the polygon (`wrapped`).

## split.txt

The segment build and the intersection splitter alone, which the overlay rows
above reach only through their final shapes. `split_solver_fragment_test.odin`
replays every row. Written by a Rust program that is built into a copy of the
crate, to reach its crate-private `BuildSegments` and `SplitSolver`.

These are the results of i_overlay 9.5.0, whose segment build and splitting
9.5.0 keeps.

It reads the `case` rows of `overlay_int.txt` (remake `split.txt` after
`overlay_int.txt`). Fields longer than 512 characters are written as `fnv:<h>`,
as above. Segments are `<n>` followed by `n` times `<ax> <ay> <bx> <by> <subj>
<clip>`, the count of a string segment's `clip` being its direction bits.

- `case <id> <subj> <clip>`: further cases, in `overlay_int.txt`'s format:
  random triangles and self-crossing polygons up to the coordinate limit,
  near-parallel long edges, vertical edges on the fragment solver's column
  borders, a grid of thin rectangles, and duplicate and reversed contours.
- `build <id> <count> <keep> <flags> <segments>`: the segments of every
  subject, then clip, contour of the case appended with `append_path_iter`
  (`ShapeType::Subject`, then `Clip`) into an empty list of count `0`
  `ShapeCountBoolean` or `1` `ShapeCountString`, `keep_same_line_points`
  `0` or `1`; `flags` is each call's result as `0`/`1` (`-` for none).
- `split <id> <count> <keep> <solver> <any> <segments>`: those segments after
  `SplitSolver::new().split_segments` with the solver `0` LIST, `1` TREE,
  `2` FRAG, `3` AUTO, `4` List with MEDIUM_LOW precision, `5` Tree with LOW,
  `6` Frag with MEDIUM, `7` Auto with ABSOLUTE (cases of 2,000 points or more:
  `1` to `3` only); `any` is its result.
