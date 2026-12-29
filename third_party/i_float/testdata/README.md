# i_float goldens

What i_float 5.0.0, the version mln-rs's `Cargo.lock` pins, computes for the
instantiation mln-rs reaches through i_overlay: `FloatPointAdapter<[f64; 2],
i32>`, `IntPoint<i32>`, `IntVector<i32>`, `IntRect<i32>`, `Triangle` on `i32`
points, the `i32`/`i64`/`u64`/`f64` number traits and
`CompositeUIntProduct<u64>`. `golden_test.odin` feeds every input to this
package and compares every result bit for bit.

Every f64 is the 16 lowercase hex digits of its bits, every integer is
decimal; fields are separated by tabs; lines starting with `#` are comments.

## adapter.txt

Rows apply in order:

- `cloud <name>` starts a point set; `point <x> <y>` adds a point to it.
- `iter conservative <result>` is `FloatPointAdapter::with_iter_conservative`
  over the set, `iter <bits> <result>` is `with_iter_and_coordinate_bits`.
- `rect <bits> <min_x> <max_x> <min_y> <max_y> <result>` is
  `with_coordinate_bits` on that rectangle.
- A result is `ok <dir_scale> <inv_scale> <offset x> <offset y> <rect min_x
  max_x min_y max_y>`, or `invalid` where the crate panics (invalid bounds or
  coordinates, or more than 30 coordinate bits): the Odin code returns the zero
  adapter there.
- `convert <x> <y> <ix> <iy> <fx> <fy>`: on the last valid adapter,
  `float_to_int([x, y]) = [ix, iy]` and `int_to_float([ix, iy]) = [fx, fy]`.
- `sqr <value> <result>`: `round_sqr_len_to_int(value)` on the last valid
  adapter.

The point sets are the polygons of mln-rs's style test data
(`crates/core/style/testdata/geometry_data/multi_polygon_{1,2}.geojson`) as
longitude and latitude and projected to Web Mercator world coordinates with
the clip box mln-rs's offline cover adds, seeded random clouds at magnitudes
from subnormal to `1e300` (past the `2^500` coordinate limit), and edge sets:
empty, single and repeated points, signed zeros, adjacent floats, the
coordinate limit and the next float past it, NaN and infinities, thin boxes
and half-unit ties. The explicit rectangles add, for each of the four
distances from the rounded centre to a bound, one whose span of 2^53 + 1
rounds the centre so that this distance alone exceeds a power of two and
sets the scale. Each adapter converts up to 64 of its points, the
rectangle's corners and centre and random interior points.

## int.txt

One row per check, named by its first field:

| Row | Checks |
| --- | --- |
| `point` | `IntPoint` cross and dot products, `sqr_length`, `sqr_distance`, `cmp`, `Sub`, `Add` (wrapping), `is_in_safe_range`, `Display` |
| `vector` | `IntVector` cross and dot products, `sqr_length`, `Display` |
| `rect` | `IntRect::with_ab`, `contains`, `contains_exclude_borders`, `contains_with_radius`, `add_point`, `unsafe_add_point`, `is_in_safe_range`, `width`, `height` |
| `tri`, `contain` | every `Triangle` predicate, on random, small-grid and collinear triangles, with vertices and edge points as probes |
| `mul`, `add`, `sub`, `cmp`, `div` | `CompositeUIntProduct<u64>`'s `multiply`, `checked_add`, `checked_sub` (`ok` 0 for `None`), `cmp` and `divide_with_rounding` (inputs within its preconditions) |
| `i32`, `i64`, `u64`, `f64` | the number-trait methods, `-` where the method panics (`ilog2` of a non-positive value, `isqrt` of a negative one) |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another i_float version.
