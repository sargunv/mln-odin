`corpus.txt` holds, for 2,000 pseudorandom texts and 4,000 pseudorandom labels, a hash of what mln-rs's label layout
(crates/core/engine/src/text: arabic.rs, bidi.rs, line_breaks.rs, tagged_string.rs, shaping.rs) returned for each.
text_shaping_test.odin makes the same cases from the same generator and compares the hashes.

The oracle, the Rust program that wrote these files, is optimized, as mln-rs ships.
