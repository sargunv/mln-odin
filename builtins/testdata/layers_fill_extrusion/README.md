What the fill extrusion layer's own Rust sources make of random polygons that the render suite doesn't draw, one case
per line:

- `roofs.jsonl`: `build` of roof/mod.rs, in the format of `../replay/roof_build.jsonl` (`../replay/README.md`): the ten
  pitched shapes of the style spec in turn over 200 polygons, then the six experimental ones in turn over the first 120
  of them. layers_fill_extrusion_roof_test.odin replays it.
- `rounded_corners.jsonl`: `round_polygon_corners` of rings.rs,
  `{"in":{"polygon":[ring,...],"distance":f64},"out":[ring,...]}`. layers_fill_extrusion_rings_test.odin replays it.

The polygons are rectangles, L, T, U and cross shapes and stars of 9 to 9000 tile units, some turned, some with a hole,
with points along the walls or with repeated points, some not closed, some past the tile's edge.

The oracle, the Rust program that wrote these files, is an optimized build of the Rust files.

`roof_edges.jsonl` and `corner_edges.jsonl` have the same formats and hold small polygons whose points line up,
coincide, cross or nearly do: each is one that a single wrong comparison or tolerance in the Odin code of the roofs or the
rings gets wrong, where the other cases don't notice. They are lines of a longer corpus of such polygons, from a Rust
program, an optimized build of the same Rust files. `roof_edges.jsonl` ends with its polygons under each of the
experimental shapes.
