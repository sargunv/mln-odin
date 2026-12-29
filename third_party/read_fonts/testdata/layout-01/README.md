# read_fonts goldens: layout-01 (OpenType layout common tables)

What read-fonts 0.46.0 reads from the layout common tables
(`tables::layout`: script, language system, feature and lookup lists,
lookup flags, Coverage and ClassDef of all four formats, and the
header-selected lookup lists):

- `<font>.layout.txt`, one per corpus file (`../README.md`): for each font
  of the file, GDEF's glyph and mark attachment class definitions and its
  mark glyph set coverages; and for GSUB and GPOS the script list (scripts,
  language systems, each feature tag's index from every language system,
  `ScriptList::select` for the OpenType tags of a dozen Unicode scripts),
  the feature list and the lookup list (lookup flags, mark filtering sets,
  subtables, extension subtables followed), with every Coverage and
  ClassDef a subtable starts with expanded to its glyph to index or class
  runs (`iter`), a `get` sweep over its glyphs and probes at the 16- and
  24-bit limits. The tables are found through the headers' original 16-bit
  offsets (bytes 4, 6 and 8 of GSUB and GPOS; 4, 10 and 12 of GDEF), so no
  GSUB, GPOS or GDEF reader is needed.
- `system-fonts.sha256`: the SHA-256 of `<font>.layout.txt`
  for each macOS font (`../README.md`).
- `synth.txt`: synthesized Coverage and ClassDef tables of every format
  (well-formed, empty, unsorted, overlapping, reversed, truncated, at the
  16- and 24-bit limits, unknown formats), lookups, lookup lists of both
  offset widths through `SelectedLookupList`, the OpenType spec's chapter 2
  examples 1 to 3 and broken script and feature lists, `LookupFlag`'s
  operations, and `ScriptTags::from_unicode`. Each `case` line carries the
  case's bytes in hex.

`port__tables__layout__layout_matches_read_fonts` and
`port__tables__layout__synthesized_tables_match_read_fonts`
(`../../tables_layout_test.odin`) build the same text through the Odin port
(the synthesized cases from the hex of the `case` lines) and compare it with
`golden_expect`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
