What the fill and the fill extrusion layer's own Rust sources make of tiles, and what queries of the extrusions hit.

- `layouts.txt`: generated tiles laid out through `mln_engine::bench::TileLayout`. A `case` line has the case's number
  and name and the tile (overscaled zoom, z, x, y), `style` the style, and `feature` lines the tile's features: the id,
  the number of properties and each one's name and value (`u`, `i`, `d` or `s` before it for its type), then the number
  of polygons, of each one's rings and of each ring's points, and those. A `bucket` line has a layer's id, how many
  bytes its bucket is on the wire (`mln_wire`, without a context), their FNV-1a, the bucket's greatest and least
  elevation and, of an extrusion, `interpolation_factor` of its color at five zooms from the tile's (-0.5, 0, 0.3, 0.75,
  1.5); or `none`. The styles draw constant, data-driven, composite and feature-state values, patterns, rounded corners,
  every roof shape, colors by elevation and sort keys, on Mercator and on the globe. The last case isn't generated: its
  extrusions' colors by elevation fill the texture of them and go past it.
- `hits.txt`: generated extrusions seen from generated cameras, and where `hit` of fill_extrusion/query.rs says that points
  and boxes of the screen meet them. A line has the case; the view's width, height, whether it is the globe, zoom, pitch and
  bearing, its center 40.7722, -73.9929; the roof's shape (its place in the enum), direction and orientation; the base,
  height and roof height; the offset; the rings of tile 14/4824/6156; and the queries: each one's points, and the distance
  or `miss`. layers_fill_extrusion_query_test.odin reads it.
- `ground_hits.txt`: what the queries of `hits.txt` hit where the extrusions stand on the ground of a DEM that rises 2 m a
  pixel eastward and 1 m southward: a line for each case, with the distance or `miss` of each query. The same file reads it.
- `buckets.txt`: buckets that Rust laid out while its render suite drew: the layer type, the render test,
  source, tile, reply and layer it is from, and the bucket's bytes.

layers_fill_extrusion_bucket_test.odin reads `layouts.txt` and `buckets.txt`.

The Rust program that wrote these files, an optimized build of the Rust files, is not in this tree. It cut `buckets.txt`
from a dump of the replies that the tile workers sent while the render suite drew.

The fill extrusions' buckets in both files have three more bytes since mln-rs 6ac0fa2e9, the flags of the layers that
draw them. They were put into the bytes by hand, from the styles, and the lengths and hashes follow from them.
