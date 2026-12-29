# bitmap-01 goldens

These files record what read-fonts 0.46.0 reads from the embedded bitmap
tables: `EBLC`/`EBDT`, `CBLC`/`CBDT` and `sbix`. The build matches
`../README.md`: default features, with overflow checks off. The tests in
`../../tables_bitmap_test.odin` read the fonts here, and the golden test
builds the same text through this package and compares it exactly, using
`golden_expect`.

## Corpus

The shared corpus (`golden_corpus`, `../README.md`), then the bitmap corpus
(`bitmap_corpus` in the test):

- `fonts/ttf-parser-bitmap.otb`: ttf-parser's `bitmap.otb` test font, an
  EBLC/EBDT font copied from the crate in the cargo registry;
- `fonts/synth-bitmaps.ttf`: synthesized tables with every index subtable
  format (1 to 5) and image format (1, 2, 5, 6, 7, 8, 9, 17, 18, 19), their
  bad offsets, unknown formats and truncations, sparse and duplicate glyph
  arrays, and an `sbix` table with `png `, `dupe`, `jpg ` and `tiff`
  glyphs, empty glyphs, a record too short for its header, and offsets past
  the strike's end or in reverse order;
- `fonts/standin-embedded-bitmaps.ttf` and `fonts/standin-cbdt.ttf`: the
  unit tests' fonts. read-fonts' own tests read `EMBEDDED_BITMAPS` and
  `CBDT` from its unpublished `font-test-data` crate; these stand-ins hold
  the values those tests assert (the oracle checks each assert against
  them before writing);
- four macOS system fonts with bitmap tables (Apple Color Emoji's `sbix`,
  and the `EBLC`/`EBDT` of Courier New, PT Sans and Euphemia UCAS), used
  only when their SHA-256 matches the recorded one.

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `fonts/*` | The bitmap corpus files the oracle writes. | `port__tables__cbdt__tests__*`, `port__tables__ebdt__tests__*` and the golden test |
| `<font>.bitmap.txt` | For each face of each corpus file: `maxp`'s glyph count; then for `EBLC`/`EBDT` and `CBLC`/`CBDT`, each table's accessors and byte ranges, each strike's `BitmapSize`, its `IndexSubtableList` and every `IndexSubtable`, and for each glyph from one before the strike's first to one after its last, its `BitmapLocation` and the `BitmapData` (metrics, and the image's format, length and FNV-1a 64 digest, or a composite's components); then the `sbix` header, strikes and each glyph's `GlyphData`. Glyph ranges longer than 64 are written for a sample of glyphs, followed by a digest of every glyph's line. Files of at most 64 KiB also get, for each table at every length from empty to whole, the line count and digest of its section with that table truncated. Errors are read-fonts' Display text. | `port__tables__bitmap__bitmaps_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.bitmap.txt` for each macOS font (`../README.md`). | `port__tables__bitmap__bitmaps_match_read_fonts` |

A system font that is missing, or whose hash differs, has no file here, and
the test skips it.

## Oracle

It reads the shared corpus from `testdata/fonts/`, which the `lib` binary
writes.
