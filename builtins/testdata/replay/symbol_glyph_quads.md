`symbol_glyph_quads.jsonl` is the corpus of recorded calls of `glyph_quads`
(crates/core/builtins/src/layers/symbol/quads.rs): one call per line that symbol layout made while Rust's render
suite drew, with what Rust makes of it when the glyphs of a line stand in groups: alone in the first line of the file,
in twos in the second, in threes in the third, and so on. layers_symbol_quads_test.odin replays it.

README.md beside it has the record format.
