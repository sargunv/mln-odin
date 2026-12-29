What tools/bench/workload gives, which the `port__*` tests of tools/bench/workload compare with:

- `cameras.txt`: every 7th frame of each camera path: the path, the frame, and the bits of the camera's latitude,
  longitude, zoom, bearing and pitch in hex (`-` for one that isn't set).
- `styles.json`: for each text of the snapshot's `styles/liberty.json`, each path's style, or the text that Rust panics
  with; and the values that read no style.
- `manifests.json`: what `Manifest::parse` makes of each text, or its error.

The oracle, the Rust program that wrote these files, compiles the crate's sources as they are, optimized, as the
benchmarks run them.
