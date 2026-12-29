# read_fonts goldens: layout-03 (layout variations and device tables)

What read-fonts 0.46.0 reads and evaluates from the layout tables' variation
and device data (`tables::layout`: Device and VariationIndex tables,
FeatureVariations with its condition sets and feature table substitutions,
conditions of formats 1 to 5, lookup variations):

- `<font>.layout-var.txt`, one per corpus file (`../README.md`): for each font
  of the file, its axis count (from `fvar`'s header), GDEF's item variation
  store, and for GSUB and GPOS the FeatureVariations table: its records,
  condition sets with every condition, feature table substitutions with
  their alternate features, lookup variations, and at a grid of normalized
  coordinates the selected record (`index_for_coords` and
  `index_for_coords_with_delta`) and every feature's applied lookup
  variations. The tables are found through the headers' 32-bit offsets
  (byte 14 of GDEF 1.3, byte 10 of GSUB and GPOS 1.1), so no GSUB, GPOS or
  GDEF reader is needed.
- `system-fonts.sha256`: the SHA-256 of `<font>.layout-var.txt`
  for each macOS font (`../README.md`).
- `synth.txt`: synthesized Device and VariationIndex tables, conditions of
  every format, condition sets and FeatureVariations tables (well-formed,
  truncated, malformed, deep and expensive), evaluated at a grid of
  coordinates with three delta functions (zero, a synthetic one with an
  error, and `store_deltas` over the one-region store of the first line).
  Each `case` line carries the case's bytes in hex.

`port__tables__layout__feature_variations_match_read_fonts` and
`port__tables__layout__synthesized_variation_tables_match_read_fonts`
(`../../tables_layout_condition_test.odin`) build the same text through the
Odin port (the synthesized cases from the hex of the `case` lines) and
compare it with `golden_expect`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
