`symbol_glyph_quads.jsonl` is the corpus of recorded calls of `glyph_quads`
(crates/core/builtins/src/layers/symbol/quads.rs): one call per line that symbol layout made while Rust's render
suite drew, with its result. layers_symbol_quads_corpus_test.odin replays it.

README.md beside it has the record format.
