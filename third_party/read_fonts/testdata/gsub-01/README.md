# read_fonts goldens: gsub-01 (the GSUB table)

What read-fonts 0.46.0 reads from the GSUB table (`tables::gsub`: the
header, the lookup list it selects, `SubstitutionLookup` and the
substitution subtables of every lookup type, in their 16- and 24-bit
formats):

- `<font>.gsub.txt`, one per corpus file (`../README.md`): for each font of
  the file, the GSUB header read through `Gsub` (version, every offset and
  byte range, `min_byte_range` and `min_table_bytes`, the script, feature
  and lookup lists it selects and the original and extended ones, the
  feature variations), then every lookup of the selected lookup list read
  as a `SubstitutionLookup`: its type, flag and mark filtering set, and its
  subtables through `SubstitutionLookup::subtables` (extensions followed):
  single substitution deltas and substitutes, sequences, alternate sets,
  ligature sets and ligatures, reverse chaining coverages and substitutes,
  each with its fields, byte ranges, `min_byte_range`, `min_table_bytes`
  and coverage (format, population, covered glyphs). An extension lookup
  also lists its `ExtensionSubtable`s.
- `system-fonts.sha256`: the SHA-256 of `<font>.gsub.txt`
  for each macOS font (`../README.md`).
- `synth.txt`: each table's `MIN_SIZE`, the `Default` tables, and
  synthesized GSUB headers (versions 1.0, 1.1, 1.2 and 2.0, null, zero and
  out-of-bounds offsets, headers too short for their version's fields),
  lookups (every lookup type and subtable format, null and out-of-bounds
  offsets, truncated arrays, 24-bit glyphs and offsets, empty, mixed and
  malformed extensions, unknown types and formats) and extension subtables.
  Each `case` line carries the case's bytes in hex.

`port__tables__gsub__gsub_matches_read_fonts` and
`port__tables__gsub__synthesized_gsub_matches_read_fonts`
(`../../tables_gsub_test.odin`) build the same text through the Odin port
(the synthesized cases from the hex of the `case` lines) and compare it with
`golden_expect`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
