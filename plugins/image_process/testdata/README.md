# What Rust's image-process plugin does

`scenes.txt` is what the plugin of `crates/plugins/image-process` did against a recording host, written by a Rust
program, which builds the plugin's own sources (serde_json 1.0.154 with mln-rs's features).

A `<` line is a kind of scene and its seed, and the `>` lines after it are the scene's trace: each call the plugin made
on the host with its arguments, the host's answer (drawn from the seed's random numbers, in call order), each handle's
drop, and the result. With a count, it is that many scenes from the seed on, and the `>` line holds the number of lines
in their traces and its FNV-1a hash. Floats are their bits in hex, every NaN `nan`.

- `plugin`: makes the program and instances, before and after `init`.
- `parse`: parses a source target and operations of random JSON, some of it wrong, and drops them.
- `run`: evaluates and prepares an instance for four frames. The uniform blocks of its draws are the plan's passes.

`layer_test.odin` runs the same scenes on the same host and compares the traces.
