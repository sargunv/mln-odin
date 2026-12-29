# engine-map-02: goldens of `map/map.rs`

`camera_fitting.tsv`: 66 random maps and the areas to fit in them, one per line, as tab-separated columns: the index of
the projection (`PROJECTIONS` in `map_map_test.odin`), the map's width and height, then 16 `f64`s as the hex of their
bits: the area's two corners (latitude, longitude), the fit's pitch and bearing, its margin (top, left, bottom, right),
the map's lowest and highest zoom and highest pitch (below 0: the default limit), the fit's focus and its highest zoom.
What follows is what Rust's `Map` answers, `-` for `None` and `!<message>` for an error: `camera_for_lat_lng_bounds`
(latitude, longitude, zoom, bearing, pitch), `camera_for_lat_lngs` with the first corner as the center and the map's
pitch, then for the first camera `lat_lng_bounds_for_camera` and its unwrapped twin (south, west, north, east), and the
map's camera after `jump_to`. Among the lines after the 48th are fits that never settle.

`camera_ops.txt`: 20 scripts of map operations, one per line, a new map with each `map`: the operation, then its
arguments as the hex of `f64` bits, `-` for one that isn't set (`apply_op` in `map_map_test.odin`, and `camera_ops.rs`
of the oracle, name them). `camera_ops.expected.txt`: line by line, the operation, what it answered, then what Rust's
`Map` shows: the camera, the map's and its updates' generations, whether a transition, a gesture, the globe and an
update are under way, when it repaints, its events in order (a letter each) and how many commands ended.

The oracle, the Rust program that wrote these files, is optimized as mln-rs ships. It chose the lines among many random
cases; the Odin code answers the others bit for bit too.
