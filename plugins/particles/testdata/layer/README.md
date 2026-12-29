# What Rust's particle overlay layer does

`scenes.txt` is what the plugin of `crates/plugins/particles` did against a recording host, written by a Rust program,
which compiles the plugin's own sources.

A `<` line is a kind of scene and its seed, and the `>` lines after it are the scene's trace: each call the layer made on
the host with its arguments, the host's answer (the frame's values, or drawn from the seed's random numbers in call
order), each handle's making and drop, and the callback's result. A `prepare` scene is up to 12 frames of two layers of
one plugin, between which some of the properties, style images, sizes and times change. A `sprites` scene is 24 frames of
a layer that always draws, between which its image's name and the images change. With a count, it is that many scenes from
the seed on, and the `>` line holds the number of lines in their traces and its FNV-1a hash. Floats are their bits in
hex, every NaN `nan`. The build is optimized, as `../README.md` says why.

`layer_test.odin` runs the same scenes on the same host and compares the traces.
