# geo-types goldens

What geo-types 0.7.21, the version mln-rs's `Cargo.lock` pins, computes for
each operation of this package whose result depends on its input. The tests
`port__geometry__<op>_matches_geo_types` in `geometry_test.odin` run each case
through this package and compare the outputs exactly (bit patterns for `f64`).

`corpus.tsv` holds one case per line, `op/type <TAB> source <TAB> input <TAB>
output`, after a header of `#` lines that numbers the sources:

| Op | Input | Output |
| --- | --- | --- |
| `polygon_make` | a polygon's rings | the rings after `Polygon::new` closed them |
| `line_string_is_closed` | a ring | `true` or `false` |
| `line_string_close` | a non-empty ring | the ring after `LineString::close` |
| `rect_make` | two corners | `Rect::new`'s `min` and `max` |
| `rect_to_polygon` | two corners | `Rect::new(..).to_polygon()` |
| `triangle_make` | three vertices | `Triangle::new`'s stored vertices |
| `triangle_to_polygon` | three vertices | `Triangle::new(..).to_polygon()` |
| `point_cross_prod` | three points | `Point::cross_prod` |
| `coord_add`, `coord_mul`, `coord_div` | a coordinate and a coordinate or scalar | `+`, `*`, `/` |

Each op runs on `f64` and on `i16` (the type suffix). An `f64` is written as
its 16 hex digit bit pattern, an `i16` in decimal; a coordinate is `x,y`; a
list of coordinates is joined by `;` (`-` when empty); a polygon's rings,
exterior first, are joined by `|`.

Source 0 is generated edge cases: signed zeros, NaNs (both signs and a
signalling payload), infinities, subnormals, `f64::MAX`, empty and
one-coordinate rings, rings that close on `-0`/`0`, rings that never close on a
NaN, and clockwise, collinear, identical and NaN-oriented triangles, plus
pseudo-random triangles over those values; for `i16`, the type's extremes and
small values whose arithmetic does not overflow. The other sources are the
files that `git ls-files '*.json' '*.geojson'` lists in mln-rs:
the coordinates of their GeoJSON geometries, as mln-rs's GeoJSON conversion
hands them to geo-types, capped per file to keep the corpus small (the oracle's
`MAX_PARTS`, `MAX_RING` and `MAX_WINDOWS`).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another geo-types version, or
to sample mln-rs's current GeoJSON; the tests do not read mln-rs's files themselves, so a changed file never makes them fail.
