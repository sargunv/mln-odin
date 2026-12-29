# What Rust's debug overlays do

Each file is what `crates/plugins/debug-overlays` did against a recording host, written by a Rust program from its own
scenes.

A `<` line is an input, and the `>` lines after it what the plugin then did: its descriptor, the program it made, each
buffer, mesh and draw of a frame, each handle's drop, the colors and errors of the expression. Floats are their bits in
hex, every NaN `nan`; a vertex buffer has the FNV-1a hash of its bytes and its first four vertices.

`tile_boundaries_test.odin` replays the inputs and compares every line.
