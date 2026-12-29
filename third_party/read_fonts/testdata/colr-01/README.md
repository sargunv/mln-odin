# read_fonts COLR goldens

What read-fonts 0.46.0's COLR table (`tables::colr`, generated and
hand-written) reads from every font of the shared corpus (`../README.md`),
two COLRv1 test fonts, and synthesized paints and tables.
`port__tables__colr__goldens_match_read_fonts`
(`../../tables_colr_test.odin`) builds the same text through this package and
compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.colr.txt` | The font's COLR table: its header fields, byte ranges and minimum size; the v0 base glyph and layer records, `v0_base_glyph` around each record's glyph and `v0_layer` past the end; the v1 base glyph list with each paint tree (to depth 12), `v1_base_glyph` around each glyph, the layer list and `v1_layer` past its end, the clip list with each clip box and `v1_clip_box` around each range; the variation index map and item variation store. A font without COLR, or one that does not parse, gives one line of read-fonts' Display text. |
| `system-fonts.sha256` | The SHA-256 of `<font>.colr.txt` for each macOS font (`../README.md`). |
| `colr_1.ttf.cuts.txt`, `colr_1_variable.ttf.cuts.txt` | For the font's COLR table cut to every length up to 64 and a spread past that, one line: each list's status and the first and last v1 base glyph, layer and clip box that still read. |
| `synth.colr.txt` | Every paint format over patterned bytes, whole and cut short; paints whose child offsets point at a solid paint and past the end; color lines of each extend value; composite modes known and not; clip boxes of each format; the stand-in for `font_test_data::colr::PAINT_GLYPH2` cut at every length; the defaults; COLR tables with v0 records out of order, v1 offsets past the end and an unknown version. |
| `colr_1.ttf`, `colr_1_variable.ttf` | COLRv1 test fonts from ttf-parser 0.25.1's `tests/fonts/`, under the Apache License 2.0 (`colr_1_LICENSE`). |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
