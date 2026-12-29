# What Rust's location puck does

`scenes.txt`, `images.txt`, `edges.txt` and `corners.txt` are what the plugin of `crates/plugins/location-puck` did on a
recording host over random scenes, `shapes.txt` what its `polygons_intersect` and `visible_outline` gave. A Rust program
builds the plugin's own sources (glam 0.34.4, as mln-rs's `Cargo.lock` pins it) and writes them.

The build must be optimized: only then does an angle's sine and cosine come from one `__sincos_stret`.

In a scene, a `<` line is what the host does with the plugin or one of its two instances. The lines after it are every
call the plugin then makes on the host, each followed by its answer (`=`, or `fails`), the evaluation or error it
returns, and each handle's drop. Floats are their bits in hex, every NaN `nan`; a vertex or index buffer has the FNV-1a
hash of its bytes, and a projection is told by the first number of its matrix. The arguments of `project_tile_point` hold
what `anchors`, `Ground::part_point` and `visible_outline` compute, the `block` after a `push_at` what `Ground::draw`
does, and `push_point_feature` tells a hit.

In `images.txt` the puck and its bearing always show images and queries are near them. In `edges.txt` many answers are edges: numbers past the ends of their ranges, infinities and NaNs, and empty images.
In `corners.txt` they are at the limits that the plugin compares with (`corner` in `src/host.rs.in`), and in some scenes
the host's calls often fail. Its scenes (`CORNER_SEEDS`) were picked from 401 because one-operator changes of the Odin code that
the other files do not notice fail there.

`layer_test.odin` replays the files: the Odin code must make the same calls with the same arguments in the same order.
