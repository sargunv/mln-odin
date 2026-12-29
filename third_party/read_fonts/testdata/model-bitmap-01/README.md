# model-bitmap-01 goldens

What read-fonts 0.46.0's bitmap model (`src/model/glyph/bitmap.rs`) answers for the bitmaps of a font,
built as `../README.md` says (default features, overflow checks off).
`port__model__glyph__bitmap__bitmap_glyphs_match_read_fonts` (`../../model_glyph_bitmap_test.odin`)
builds the same text through this package and compares it exactly with `golden_expect`.

## Corpus

The shared corpus (`golden_corpus`, `../README.md`), then `bitmap_glyph_corpus` in the test:

- the fonts of `../bitmap-01/fonts/`;
- four macOS system fonts with bitmap tables (Apple Color Emoji's `sbix`, and the `EBLC`/`EBDT` of
  Courier New, PT Sans and Euphemia UCAS), used only when their SHA-256 matches the recorded one;
- the fonts here.

## Files

| File | What it holds |
| --- | --- |
| `fonts/cbdt.ttf`, `fonts/embedded_bitmaps.ttf`, `fonts/noto_handwriting-sbix.ttf` | `CBDT`, `EMBEDDED_BITMAPS` and `NOTO_HANDWRITING_SBIX` of `font-test-data`, which the Rust tests read. The crate is not published: they are copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). |
| `fonts/synth-model-bitmaps.ttf` | Edge cases the oracle writes, in 1001 units per em. `sbix`: chains of `dupe` entries as long as is followed and one longer, a cycle, short and mis-signed PNGs, sizes at and past the limit, outlines (simple, composite, hollow, unreadable, without a bearing) behind the images, strikes that tie, have no size, no glyphs or a bad offset. `CBDT` and `EBDT`: every bit depth padded and packed, contents that are not read, strikes that tie or have no horizontal or vertical size. |
| `fonts/synth-model-bitmaps-empty.ttf` | An `sbix` and an `EBLC` without strikes, a `CBLC` without its `CBDT`, and a `head` with no units per em. |
| `fonts/synth-model-bitmaps-unreadable-sbix.ttf` | An `sbix` too short to read before a good `CBDT`, a cut `EBDT`, and no outline tables. |
| `mutants.txt` | For each font of `mutant_fonts`, the FNV-1a 64 of the same dump of 24 mutants: the font cut short, or with one to four bytes overwritten, half of them near the start of a table (`mutant` in the oracle's `src/lib.rs`, `golden_mutant` in `../../golden.odin`). `port__model__glyph__bitmap__mutants_match_read_fonts` compares it. |
| `<font>.bitmap-glyphs.txt` | For each face of each corpus file: its glyph count and units per em; the table, strike count and emptiness of the strikes that several source orders give; then, for each bitmap table the font has, every strike's size and the metrics, placement, extents (as `f32` bits) and pixel data (kind, length, and FNV-1a 64 of at most its first 1024 bytes) of every glyph that has a bitmap, and, for a list of sizes, the strike `select` returns and the bitmaps `select_bitmap` returns for every glyph (their count and digest). Fonts of 64 glyphs or more get lines for a sample of glyphs; the digests cover all. |
| `system-fonts.sha256` | The SHA-256 of `<font>.bitmap-glyphs.txt` for each macOS font (`../README.md`). |

The test skips a system font that is missing or whose hash differs.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. Before it writes anything it runs the
main asserts of the Rust tests on the `font-test-data` fonts.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the corpus.
