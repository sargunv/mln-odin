# What Rust's particle overlay model computes

`model.txt` is what `schema.rs`, `camera.rs` and `travel.rs` of `crates/plugins/particles` compute, written by a Rust
program, which compiles those files themselves.

A line is one case, `<kind> <inputs> = <outputs>`. Floats are their bits in hex, every NaN `nan`, and an absent value or
an error `-`. The `travel` lines are the frames of layers in turn; `true` starts a new layer. The build is optimized
because an optimized one takes an angle's sine and cosine from one `__sincos_stret`, as the Odin code does, and an
unoptimized one rounds some of them differently; the `rates` lines are such angles.

`camera_test.odin` computes the outputs from the inputs and compares the texts.
