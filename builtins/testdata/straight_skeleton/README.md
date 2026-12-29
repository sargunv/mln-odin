# Straight skeletons

`cases.tsv` holds what the straight-skeleton solver of mln-rs's roofs (roof/straight_skeleton.rs) builds of polygons that
reach its rare branches. layers_fill_extrusion_roof_straight_skeleton_test.odin builds them one after another with one
solver, and compares bit for bit where goldens are exact. Fields are separated by tabs, and every f64 is the 16
lowercase hex digits of its bits:

- `case`, name: starts a case.
- `ring`, then x and y of every point: one ring, the outer one first. A case with no `ring` row has no rings.
- `ok`, vertex count, face count; then one `vertex` row (x, y, time) per vertex and one `face` row (the edge's start
  and end, the face's vertex indices separated by spaces) per face, in order.
- `none`: the solver refuses the polygon.
- `end`: ends the case.

| Cases named | What they hold |
| --- | --- |
| `spec/<test>[/<n>]`, `regressions/<test>[/<n>]` | The polygons of geo-straight-skeleton's own tests: its specification table, invalid inputs, jittered ellipses, rings touching at a vertex. |
| `edge/<what>` | Empty and short rings, NaN and infinities, duplicates, signed zeros, huge, tiny, subnormal and overflowing extents, slivers, figure-eights, collinear rings and points, holes that equal, touch, share an edge with or nest in other rings, exact ties. |
| `properties/<generator>/<n>` | Random rectilinear polygons with holes, road strips, near and touching holes, stars and grids. |
| `fixture/<render test>/<n>`, `roof/<render test>/<n>` | The footprints of the render tests with roofs, and the rings that their roofs were built over. |
| `input/<n>`, `shape/<n>`, `sliver/<what>/<n>` | Small and nearly degenerate polygons: points that coincide or almost do, holes that touch, cross, nest or lie outside, triangles around the area tolerance. |
| `touch/<n>`, `exact/<what>/<n>` | Holes whose tips lie less than, about or more than a tolerance apart, and points exactly a tolerance apart. |
| `engine/<n>` | Random polygons that are turned, squashed and jittered by 1e-3 down to 1e-14, whose events happen at once or nearly so. |

The oracle, the Rust program that wrote the file, is not in this tree. The file needs making again when mln-rs changes
the solver.
