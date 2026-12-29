# What Rust's gltf layer does

`scenes.txt` is what the layer of `crates/plugins/gltf` did against a recording host, written by a Rust program, which
builds the plugin's own sources (glam 0.34.3 and serde_json 1.0.154, as mln-rs's `Cargo.lock` pins them).

A `<` line is a kind of scene and its seed, and the `>` lines after it are the scene's trace: each call the callback made
on the host with its arguments, the host's answer (drawn from the seed's random numbers, in call order), each handle's
drop, and the callback's result. With a count, it is that many scenes from the seed on, and the `>` line holds the
number of lines in their traces and its FNV-1a hash. Floats are their bits in hex, every NaN `nan`.

The scenes from seed 1,000,000 on draw whole numbers, which put points on the very edges of the shapes that the layer
tests them against, and 0.04045, the last value of sRGB's linear part, where the others draw a fraction.

`layer_test.odin` runs the same scenes on the same host and compares the traces. A `prepare` scene is three frames: the
projection, the opacity, the shadows and the like change between some of them, and files are dropped, so that the layer
rebuilds its meshes, updates their paint and evicts models.
