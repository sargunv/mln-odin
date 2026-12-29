# read_fonts goldens: gpos-01 (GDEF, and single, pair and cursive GPOS)

What read-fonts 0.46.0 reads from the GDEF table (`tables::gdef`) and from
the first half of the GPOS table (`tables::gpos`: the header, the lookup list
it selects, `PositionLookup`, value records and formats, anchors, and the
single, pair and cursive positioning subtables in their 16- and 24-bit
formats):

- `<font>.gpos.txt`, one per corpus file (`../README.md`): for each font of
  the file, the GDEF header read through `Gdef` (version, every offset and
  byte range, `min_byte_range` and `min_table_bytes`, the tables it selects
  and the original and extended ones), its glyph classes (the first 24 as
  `GlyphClassDef`), mark attachment class definition, attach points,
  ligature carets (`SelectedLigCaretList` and each `CaretValue`, devices
  included) and mark glyph sets, and its item variation store. Then the
  GPOS header and every lookup of the selected lookup list read as a
  `PositionLookup`: its type, flag and mark filtering set, and the
  subtables of single, pair and cursive lookups, directly or behind an
  extension subtable (whose 8-byte header the dump reads by hand: the
  extension tables are in `../gpos-02/`). Each subtable is dumped field
  by field: value records with their device tables (a `Device`'s delta at
  24 ppem, a `VariationIndex`'s deltas from the GDEF item variation store at
  three locations), pair sets with their binary search, class pair matrices
  checked cell by cell against `class_value_records`, and anchors.
- `system-fonts.sha256`: the SHA-256 of `<font>.gpos.txt`
  for each macOS font (`../README.md`).
- `synth.txt`: `ValueFormat` conversions (`from_bits`, `from_bits_truncate`,
  `record_byte_len`, `Debug`), `GlyphClassDef::new`, `ValueRecord`s at
  several offsets and formats (their fields, devices, bytes and `Debug`),
  then synthesized single, pair and cursive subtables, anchors, GDEF and
  GPOS headers (every format, 24-bit glyphs and offsets, extended headers,
  truncations, null and out-of-bounds offsets, unknown formats). Each
  `case` line carries the case's kind and bytes in hex.
- `spec-<name>.bin`: stand-ins for the `font-test-data` crate's GPOS and
  GDEF tables that read-fonts' own tests read (that crate is not
  published), rebuilt from the OpenType spec's GPOS examples 2 to 6 and 10
  to 17 and from the GDEF examples. The oracle checks each test's
  assertions on them through read-fonts before it writes them.

`port__tables__gpos__gpos_matches_read_fonts` and
`port__tables__gpos__synthesized_gpos_matches_read_fonts`
(`../../tables_gpos_test.odin`) build the same text through the Odin port
(the synthesized cases from the hex of the `case` lines) and compare it with
`golden_expect`; the ported unit tests read the `spec-*.bin` files.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
