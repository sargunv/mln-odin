# What resvg draws

Each `<name>.png` is the document `<name>.svg` at two pixels for each of its own, as resvg 0.50.0, the renderer of
`crates/plugins/vector-sprites`, draws it with usvg's default options. A Rust program rendered them, and the images hold
its pixels without the premultiplication, which turns back into the same values.

`shapes-sized.png` and `aspect-sized.png` are two of the documents with the sprite's option `size`, 33 and 47.5, as
`crates/plugins/vector-sprites` of mln-rs 5c7a19143 draws them.

`lib_test.odin` draws the documents with the port's renderer and compares them.
