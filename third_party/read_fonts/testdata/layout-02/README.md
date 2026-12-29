# read_fonts goldens: layout-02 (OpenType contextual lookup tables)

What read-fonts 0.46.0 reads from the contextual lookup subtables
(`tables::layout`: `SequenceContext` formats 1 to 6 and
`ChainedSequenceContext` formats 1 to 5, their rule sets and rules, and
`SequenceLookupRecord`):

- `<font>.context.txt`, one per corpus file (`../README.md`): for each font
  of the file, every contextual and chained contextual subtable of GSUB
  (lookup types 5 and 6) and GPOS (7 and 8), extension subtables (7 and 9)
  followed, read through `SequenceContext` and `ChainedSequenceContext`:
  each field, array and byte range of the subtable, `min_byte_range` and
  `min_table_bytes`, every rule set and rule (null, failing and
  out-of-range ones included) and the Coverage and ClassDef tables it
  points at (format, population, byte range). The lookup list is found
  through the header's 16-bit offset (byte 8), so no GSUB or GPOS reader is
  needed.
- `system-fonts.sha256`: the SHA-256 of `<font>.context.txt`
  for each macOS font (`../README.md`).
- `synth.txt`: each table's `MIN_SIZE`, the `Default` tables,
  `SequenceLookupRecord`'s derived order, and synthesized subtables of every
  format (well-formed, null and out-of-bounds offsets, truncated arrays and
  counts that run past the data, 24-bit glyphs and offsets, input counts of
  zero, unknown formats, empty data). Each `case` line carries the case's
  bytes in hex.

`port__tables__layout__contexts_match_read_fonts` and
`port__tables__layout__synthesized_contexts_match_read_fonts`
(`../../generated_layout_2_test.odin`) build the same text through the Odin
port (the synthesized cases from the hex of the `case` lines) and compare it
with `golden_expect`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
