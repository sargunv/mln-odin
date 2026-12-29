# i_shape goldens

What i_shape 5.0.0, the version mln-rs's `Cargo.lock` pins, computes for the
instantiation mln-rs reaches through i_overlay: `IntContour<i32>`,
`IntShape<i32>` and `IntShapes<i32>` of `IntPoint<i32>`, and float paths of
`[f64; 2]` through `FloatPointAdapter<[f64; 2], i32>`. `golden_test.odin`
feeds every input to this package and compares every result exactly (floats
bit for bit).

Fields are separated by tabs; lines starting with `#` are comments. Integers
are decimal and every f64 is the 16 lowercase hex digits of its bits. Inside a
field, tokens are separated by single spaces:

- a contour is `<n> <x0> <y0> ... <x(n-1)> <y(n-1)>`;
- a shape is `<m>` followed by `m` contours;
- a shape list is `<k>` followed by `k` shapes;
- float paths, shapes and shape lists are the same with hex f64 coordinates;
- `-` is `None`.

## simplify.txt

- `contour <in> <is_simple> <simplified> <changed> <after>`: on the contour,
  `SimpleContour::is_simple` (`0`/`1`), `SimpleContour::simplified`, and
  `Simplify::simplify_contour` on a copy: its result and the copy afterwards.
- `shape ...` and `shapes ...`: the same for `SimpleShape`/`Simplify` on an
  `IntShape` and `SimpleShapes`/`Simplify` on an `IntShapes`
  (`SimpleShapes::simplified` is never `None`).
- `reuse <in> <result>`: `ContourSimplifier::simplify_contour` on one
  simplifier reused across every `reuse` row, in file order.

The inputs are hand-picked contours and shapes (too short, all-duplicate,
collinear, spikes, the coordinate range's edges and the crate's own test
cases), seeded small-grid random walks that repeat points, run straight,
reverse along an edge and turn, at several scales and offsets inside the
conservative coordinate range, convex polygons decorated with duplicates,
midpoints and spikes, random points on a wider grid, and the polygons of
mln-rs's style test data
(`crates/core/style/testdata/geometry_data/multi_polygon_{1,2}.geojson`) on the
integer grid of a conservative adapter over their points. The last
`contour` rows are four hand-picked contours in which dropping a point late
in the walk makes an already validated point collinear again (a spike back
onto a duplicate point), then 3,000 contours of 3 to 8 points with
coordinates from 0 to 2, 3 or 4, from their own seed.

## area.txt

`area <contour> <area>`: `UnsafeArea::unsafe_area` over the contour's points
(never empty), for hand-picked paths, random walks, full-range `i32`
coordinates whose sums wrap, and the style test data's rings.

## to_float.txt

Rows apply in order:

- `adapter <name> <min_x> <max_x> <min_y> <max_y>`:
  `FloatPointAdapter::new_conservative` on that `FloatRect` becomes the current
  adapter.
- `path <int contour> <float path>`: `PathToFloat::to_float` with the current
  adapter.
- `shape <int shape> <float shape>`, `shapes <int shapes> <float shapes>`:
  `ShapeToFloat::to_float` and `ShapesToFloat::to_float`.

The integer shapes are the style test data's polygons, before and after
`Simplify::simplify_contour`, and random points, corners and centres of
seeded rectangles from `1e-6` to `1e12` across (some of zero height), all
converted with `float_to_int`, so every point lies on the adapter's grid; then
empty containers.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another i_shape version.
