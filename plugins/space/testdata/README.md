# What Rust's space layers do

Each file is what `crates/plugins/space` did on a recording host over random scenes, written by a Rust program.

A `<` line is what the host does with the plugin or one of its two instances. The lines after it are every call the
plugin then makes on the host, each followed by its answer (`=`, or `fails`), the evaluation or error it returns, and
each handle's drop. Floats are their bits in hex, every NaN `nan`; a vertex buffer has the FNV-1a hash of its bytes.

In the `-edges` files most answers are edges: numbers past the ends of their ranges, transparent colors, empty images,
failing inits, and matrices whose determinant or inverse overflows.

The variants and answers of `backdrop-gradient` and the length and hash of the backdrop's shader follow the files of
`upstream/crates/plugins/space`: they were edited, not written by that program.

`starfield_test.odin` replays the files: the Odin code must make the same calls with the same arguments in the same order.
