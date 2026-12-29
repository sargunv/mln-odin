# harfrust `morx` and `mort` goldens

What harfrust 0.15.0's `src/aat/morx.rs` computes for whole tables, called the
way `AatCache` and `aat::layout::substitute` call it: the cache of every
subtable, the flags `compile_flags` gives each chain and cluster range, and the
glyphs `apply_table` leaves in a buffer. `../../shape_test.odin` does the same
through this package and compares every row exactly. Glyphs have no `GDEF`
classes. Whole fonts shaped from text are covered by the goldens one directory
up.

A glyph is `glyph:mask:cluster:vars0:vars1`, hexadecimal but for the cluster. A
text longer than 1200 bytes is written `#<length>:<FNV-1a 64 of its bytes>`.

## Rows of `synthetic.tsv`

Random tables whose five kinds of subtable cover 24 glyphs, some with more than
64 states, some truncated or with bytes changed. `table` rows start the runs of
one table:

- `table`: number, `morx` or `mort`, glyphs in the font, the table in hex, an
  `ltag` table in hex or `-`, and the caches: per subtable `kind (R C L N I, in
  lower case for mort, - if unreadable):chain:coverage:feature flags:end-of-text
  word:would-be range:end-of-text tail range:digest masks:glyph ranges`, then the
  table's would-be and end-of-text tail words, each list after a `|`.
- `run`: table number, requested language or `-`, the cluster ranges
  (`first-last:type/setting,..`, separated by `;`), direction, cluster level,
  whether unsafe-to-concat flags are produced, the buffer's `max_ops`, the
  glyphs; then whether `compile_flags` found a table and each chain's
  `flags@first-last` list; then whether `apply_table` returned `Some`, whether
  the buffer is still successful, its `max_ops` and scratch flags, and its
  glyphs.

## Rows of `fonts.tsv`

The fonts of `../fonts.tsv` that have a `morx` or `mort` table: name, glyphs,
subtables, FNV-1a 64 of the caches' text, and one hash for every 10 of 60 random
runs. The test draws the runs again from the xorshift64 generator of
`../README.md`, seeded with `0x5eedaa700003`. A run takes, in this order, a
subtable; `1 + next() % 16` glyphs, each from any glyph (one in five) or from
the subtable's glyph set; whether the text has two ranges, the first without
features; up to three of the features the chains list; its direction; and
whether unsafe-to-concat flags are produced. A hash covers every glyph's id,
mask, cluster and `vars` as little-endian 32-bit integers, then `ffffffff` after
each run. A system font's row is its name and the SHA-256 of the rest
(`../README.md`).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
