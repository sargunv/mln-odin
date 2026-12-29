# symbol_projection

`cases.txt`: what Rust's `crates/core/builtins/src/layers/symbol/projection.rs`, included unchanged, answers for 96
drawn cases (every sixth on the globe) of a view, a tile, an alignment and six line labels. The test
`port__layers__symbol__projection__matches_rust_over_drawn_line_labels` compares the Odin code's answers bit for bit.
Written by a Rust program (optimized, as mln-rs ships).

A float is the hexadecimal digits of its bits, any other number is decimal. Each case is these lines:

- the view (globe, width, height, latitude, longitude, zoom, pitch, bearing), the tile (z, x, y), the alignment (pitch,
  rotation, keep upright), the translation, the text size and the count of labels;
- for each label: anchor, segment, line offset, writing mode, hidden, follows its line, and the counted lists of its
  line's vertices, their distances and its glyphs' offsets;
- the skew, label plane and GL coordinate matrices, column by column;
- the count of the vertices of `reproject_line_labels`, and one of each glyph's four;
- for each label, over heights drawn for the vertices of its line and its anchor: five glyphs with their clip space
  points and heights of the line, its orientation with and without `keep_upright`, and its anchor's projections.
