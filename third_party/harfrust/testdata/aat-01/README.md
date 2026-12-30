# harfrust AAT layout goldens

What harfrust 0.16.2's `src/aat/{common,layout,trak,mod}.rs` make of random
lookups, `trak` tables and glyph operations, and of whole fonts. The tests of
`../../shape_test.odin` named `port__aat__*golden_*` that read this directory
run the same through this package and compare every row exactly.

A glyph is `glyph:mask:cluster:vars0:vars1`, hexadecimal but for the cluster. A
set is its ranges, `first-last,..`. `-` is an empty list, a missing value or a
missing table.

## Rows

- `leaf.tsv`: `mapping`: an OpenType feature, then its AAT type and the selectors
  that turn it on and off, in the table's order. `blocklisted`: the lengths of a
  font's `morx`, `GSUB` and `GDEF` tables, then whether its `morx` is ignored.
  `pack`: a new state, negative for one before the first of a legacy table, and
  whether it advances, then `pack_wouldbe`. `view`: a
  `SafeToBreak`'s class count, `wouldbe` and `eot_tail` (hex); then
  `wouldbe_matches` of the classes 0 to 9, each with the states 0 to 2, each not
  advancing and advancing, `wouldbe_matches(1, 0x7fff, true)`, and `eot_safe_high`
  of the states 64, 65, 100, 126, 127, 128, 129, 191, 192, 200, 255, 256, 319,
  320, 0x7fff and 0xffff.
- `lookups.tsv`: the type of the values (`u16`, `u32`, or `glyph`, a 16-bit
  glyph id), the number of glyphs in the font, an AAT lookup in hex, the set
  `collect_glyphs` makes, and the one `collect_glyphs_filtered` makes of the even
  values.
- `trak.tsv`: `table`: a `trak` table in hex and whether it can be read. The
  `run` rows that follow apply it: x scale, y scale, units per em, point size
  (the `f32`'s bits in hex), direction and `have_positions`; the glyphs, of which
  those with 0x80 in `vars1` continue a grapheme; the advances,
  `x_advance:y_advance`; then whether `apply` found a table, `have_positions`,
  and the advances after it. The largest scales show the fraction of the
  interpolated tracking.
- `context.tsv`: operations on an `AatApplyContext`: a font, for its `GDEF`
  classes; the glyphs of `first_set` in hex, or `none`; the buffer's glyphs; the
  operations; a digit per operation with a result, `1` for `Some` or `true`; then
  `buffer_is_reversed`, the buffer's length, whether it is successful, its scratch
  flags, digest masks and glyph set; and its glyphs once `remove_deleted_glyphs`
  has run. The operations are `glyph_set` and `digest:<subtables>` (the two
  `setup_buffer_*`), `clear_output`, `next` and `sync` (the buffer's),
  `output:<glyph>`, `replace:<glyph>`, `delete`, `inplace:<index>:<glyph>`,
  `reverse` and `intersects`.
- `fonts.tsv`: every font of `../fonts.tsv` and `fonts/` with an AAT table: its
  name, whether it has `morx`, `mort`, `ankr`, `kern`, `kerx`, `trak`, `feat` and
  `ltag`, its number of glyphs, and its `morx`, `mort`, `kern` and `kerx` caches,
  `<subtables>:<FNV-1a 64 of their text>`, the text being what
  `aat_golden_cache_text` in the test writes; then a hash for every 10 of 60
  random runs through `substitute`, `remove_deleted_glyphs`, `position` and
  `track`. The test draws the runs again from the xorshift64 generator of
  `../README.md`, seeded with `0x5eedaa010005`. A hash covers every glyph's id,
  mask, cluster and `vars` and its position's five fields, as little-endian 32-bit
  integers, then `ffffffff` after each run. A system font's row is its name and the
  SHA-256 of the rest (`../README.md`).

## Fonts

`fonts/` holds the fonts that the crate's own tests of these files read, and
`TRAK.ttf`, whose `trak` table has two sizes. They come unchanged from
`harfrust/tests/fonts/{in-house,rb_custom,text-rendering-tests}` of
github.com/harfbuzz/harfrust at tag 0.16.2; the published crate leaves them
out.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
