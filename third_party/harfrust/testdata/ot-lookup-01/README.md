# harfrust lookup cache goldens

What harfrust 0.16.2's lookup cache (`src/ot/lookup/mod.rs`, `coverage.rs` and
`build.rs`) makes of coverages, class definitions and lookups, and what the
lookups do to synthetic buffers, on a font without layout tables.
`../../shape_test.odin` runs the same operations through this package and
compares every row exactly. What each kind of subtable does is covered by
`../ot-lookup-02/` and `../ot-lookup-03/`.

A digest is its three masks in hex, between commas.

## Rows of `coverage.tsv`

Seeded random tables of every format, original and extended, 40 of each. One in
four has unsorted, repeated or overlapping entries, which decide how a search
ends, and one in three is cut short or has a byte changed.

- `coverage`: the table in hex (`-` for no bytes); whether it is none, and its
  search cost; the glyphs it covers of the test's list, as `glyph:index`, the
  glyph in hex; its digest under a budget of 2^30 units of work and of 3, with the
  work left, `!` before the digest of a budget that ran out.
- `class`: the same with `glyph:class` of the glyphs not in class 0, then the
  digests that adding the classes 0, 1, 2, 65535 and 65537 gives, under a budget
  of 2^30 and of 60.

## Rows of `lookups.tsv`

Lookups of up to 12 subtables of `../ot-lookup-02/tables.tsv` (`s:<name>`) and
`../ot-lookup-03/synthetic.tsv` (`p:<number>`). `cache_lookup_rows` in the test
puts their bytes together.

1. The row's number.
2. `gsub` or `gpos`, the lookup type, the lookup flag in hex and the mark
   filtering set, which the table holds only if the flag asks for it.
3. The subtables: `!` is an offset past the data, `<type>/<name>` an extension
   subtable of that type (7 or 9 is an extension in an extension).
4. The lookup: props in hex, whether it is GSUB's, whether it is reversed, the
   digests of first and second glyphs, the hot subtable, whether that keeps
   classes in the glyph info, the walk (`s`ingle, `p`airs, `e`ach) and the number
   of subtables.
5. Each subtable built, between bars: the kind's index in Rust's order, its
   digest, its coverage's format (0 to 4) and length, whether it has a coverage
   cache and whether it shares the second glyph.
6. What the budget `work:bytes` gives: the number of subtables, or `!` if it runs
   out, then the work and bytes left. The bytes are what harfrust charges on a
   64-bit target.
7. `would_apply`: `zero_context:glyphs=result`, the glyphs in hex, `-` for `None`.
8. Runs that apply the lookup to a buffer, in turn, sharing its caches: whether
   the class cache is used, whether the text runs right to left, the glyphs as
   `glyph.props` in hex, then how many steps applied and an FNV-1a 64 hash of the
   buffer after. The hash covers each glyph's id, mask, cluster and two variables
   and, for GPOS, each position's four values, attachment chain and type, all as
   little-endian 32-bit integers.

## Rows of `fonts.tsv`

Every lookup of the fonts of `../fonts.tsv` and `../font-01/fonts.tsv` and the two
below, GSUB's and then GPOS's, built in order under the font's one budget: font,
table, number of lookups, work and bytes left, and per lookup the FNV-1a 64 hash
of fields 4 and 5 above with a tab between them, its halves xored, or `-` for a
lookup that can't be built. A system font's row is its name, the table and the
SHA-256 of the rest (`../README.md`).

## Fonts

`fonts/PT_Sans-Caption-Web-Regular.ttf` is
`harfrust/tests/fonts/rb_custom/PT_Sans-Caption-Web-Regular.ttf` and
`fonts/clusterfuzz-5665051575648256-overlapping-pair-sets.otf` is
`fuzz/corpus/fuzz_shape/clusterfuzz-5665051575648256-overlapping-pair-sets.otf`
of github.com/harfbuzz/harfrust at tag 0.16.2, unchanged; the published crate
leaves them out. The unit tests of `src/ot/lookup/mod.rs` read them.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
reads the two tables files above.
