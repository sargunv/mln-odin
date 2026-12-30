# harfrust Unicode table goldens

What harfrust 0.16.2's packed Unicode 18.0.0 tables (`src/unicode/ucd_table.rs`
and `src/unicode/emoji_table.rs`) hold and what the lookups into them return.
`../../unicode_test.odin` compares every row of `tables.tsv` exactly.

Fields are separated by tabs. A hash is the 64-bit FNV-1a hash (offset basis
`0xcbf29ce484222325`, prime `0x100000001b3`) of 32-bit little-endian integers.

- `table`: a table's Rust name, then its length and the hash of its elements: a
  script by its big-endian tag, a 64-bit number as its low and high halves.
- `block`: a first index, then, for the 4096 indices from it, the hashes of what
  `ucd_gc`, `ucd_ccc`, `ucd_bmg` (its 32 bits), `ucd_sc`, `ucd_dm` and
  `emoji_is_extended_pictographic_u8` return. The blocks run up to `111000`,
  past the last code point.
- `values`: an index, then what those lookups return for it, hexadecimal: around
  the end of each lookup's table, and far past the last code point.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The tables of `../../unicode_ucd_table.odin` and
`../../unicode_emoji_table.odin` are transcribed from the crate's sources.
