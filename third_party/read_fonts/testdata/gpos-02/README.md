# read_fonts goldens: gpos-02 (mark attachment and extension GPOS)

What read-fonts 0.46.0 reads from the second half of the GPOS table
(`tables::gpos`: the mark-to-base, mark-to-ligature and mark-to-mark
subtables in their 16- and 24-bit formats, the extension subtable, and
`PositionLookup::subtables`):

- `<font>.gpos-marks.txt`, one per corpus file (`../README.md`): for each
  font of the file, every lookup of the GPOS lookup list: its type, flag and
  mark filtering set; for an extension lookup, each subtable read as an
  `ExtensionSubtable` (format, lookup type, offset, byte ranges) and the
  subtable it points at; then `subtables()`: each subtable by index, the
  index one past the end, and the count of an iteration. Mark attachment
  subtables are dumped field by field: offsets and byte ranges, coverages,
  mark arrays, and base, ligature and mark2 arrays with every record's
  anchor offsets and the anchors they resolve to (a `Device`'s delta at 24
  ppem, a `VariationIndex`'s deltas from the GDEF item variation store at
  three locations). Other subtables are dumped by format and byte range
  (their fields are gpos-01's and layout's goldens).
- `system-fonts.sha256`: the SHA-256 of `<font>.gpos-marks.txt`
  for each macOS font (`../README.md`).
- `synth.txt`: the `Default` of every mark attachment table and extension
  subtable, two records read from short data, then synthesized mark
  attachment subtables of both formats, extension subtables of every lookup
  type, and lookups of every type read through `subtables()` (extension
  lookups with malformed, mixed and missing subtables), with truncations,
  null and out-of-bounds offsets and unknown formats. Each `case` line
  carries the case's kind and bytes in hex.
- `spec-<name>.bin`: stand-ins for the `font-test-data` crate's
  MARKBASEPOSFORMAT1, MARKLIGPOSFORMAT1 and MARKMARKPOSFORMAT1 that
  read-fonts' own tests read (that crate is not published), rebuilt from the
  OpenType spec's GPOS examples 7 to 9. The oracle checks each test's
  assertions on them through read-fonts before it writes them.

`port__tables__gpos__gpos_marks_match_read_fonts` and
`port__tables__gpos__synthesized_gpos_marks_match_read_fonts`
(`../../generated_gpos_2_test.odin`) build the same text through the Odin
port (the synthesized cases from the hex of the `case` lines) and compare it
with `golden_expect`; the ported unit tests read the `spec-*.bin` files.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
