# Lab showcase sessions

`<id>.jsonl` is what the Rust Lab does in a session of the showcase `<id>`, for
the tests of `lab_probes_aerial_video_test.odin`.

Written by a Rust program, which drives the Rust `Lab` over a map without a
device (on macOS on Apple silicon, whose libm the sines of aerial-video's
footprints and live-location's bearings come from).

Each session has a Lab and a map of its own. A line has a `step` and what
differs from the step before: the `effects`, the `active` showcase's snapshot,
the Lab's `revision` and `needs_tick`, what the video `players` were asked
(drops that follow each other in the order of their text, as the map has none),
the style's `layers`, `sources` and the `data` of its GeoJSON, and its `images`
with the FNV-1a hash of each frame's pixels.
