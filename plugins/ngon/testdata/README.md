# What Rust's ngon plugin does

`scenes.txt` is what the plugin of `crates/plugins/ngon` did against a recording host, written by a Rust program, which
builds the plugin's own sources (glam 0.34.4, as mln-rs's `Cargo.lock` pins it).

A `<` line is a kind of scene and its seed, and the `>` lines after it are the scene's trace: each call the callback made
on the host with its arguments, the host's answer (drawn from the seed's random numbers, in call order), each handle's
drop, and the callback's result. With a count, it is that many scenes from the seed on, and the `>` line holds the
number of lines in their traces and its FNV-1a hash. Floats are their bits in hex, every NaN `nan`.

`layer_test.odin` runs the same scenes on the same host and compares the traces. The last bits of the `point` lines of a
`shape` scene need an optimized build of the oracle, which takes an angle's sine and cosine from one `__sincosf_stret`.
