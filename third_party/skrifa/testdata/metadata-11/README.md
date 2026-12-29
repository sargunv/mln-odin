# skrifa metadata goldens

What skrifa 0.49.0's `MetadataProvider` (with read-fonts 0.46.0, as mln-rs's `Cargo.lock` builds them, overflow
checks off as in mln-rs's release builds) answers for a corpus of fonts through the calls mln-rs makes:
`font.charmap().map(ch)`, `font.axes().location(settings)` and
`font.glyph_metrics(size, location).advance_width(glyph)`.
`port__provider__golden__metadata_matches_skrifa` (`../../provider_test.odin`) builds the same text through this
package and compares it exactly, font by font.

## Files

| File | What it holds |
| --- | --- |
| `metadata.tsv` | Per font and face (`<font>	<face>	<row>	...`), or `no font` where `FontRef::from_index` fails. `charmap`: how many of the probed codepoints map (every one of the first three planes, every 257th of the rest, two past the last), the FNV-1a 64 of their glyphs (0 for none), then some characters and their glyphs. `axes`: the axis count. `location`: per list of settings the normalized coordinates' bits, or the count and hash of more than 64. `slice`: `location_to_slice` into 0, 1 and 9 coordinates that hold 123. `advances`: per location and size (`f32` bits, or `unscaled`) the glyph count, the FNV-1a 64 of the advances of the font's glyphs (every `count / 2000`th of a large font) and of three past its end, and up to 12 glyphs' advances as `f32` bits. |
| `fonts/tofu.ttf`, `fonts/LastResortHE-Regular.ttf` | `TOFU` and `LAST_RESORT_HE` of `font-test-data`, which skrifa's charmap tests read. The crate is not published: they are copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). The tests' other fonts are under `../../../read_fonts/testdata/`. |

## Corpus

`CORPUS` in the oracle's `src/main.rs` and `golden_corpus` in `../../provider_test.odin` list the same fonts in the
same order: the fonts of `crates/core/engine/tests/fixtures/`, three Noto Sans subsets of
`tools/render-test/testdata/assets/glyphs/`, fonts of `../../../read_fonts/testdata/` (variable fonts with `HVAR`,
`gvar`, `avar` and `avar` version 2; every `cmap` format and a `DMAP`), copies of them with a table hidden, cut
short or overwritten, small fonts with one subtable per `cmap` encoding record, and seven macOS system fonts. A
system font counts only when its SHA-256 matches the recorded one; the test skips a missing or different one, and
logs it. In place of its rows, the file has one: its name, then `sha256:` and the digest of the rows, each ended by a
line feed.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another skrifa version, or when a font joins the corpus.
