# skrifa autohint style goldens

The autohinter's script and style tables in skrifa 0.49.0, and the glyph
styles it assigns, built with read-fonts 0.46.0 as mln-rs's `Cargo.lock` pins
it and with overflow checks off as in mln-rs's release builds. The tests in
`../../outline_autohint_style_test.odin` build the same text through this
package and compare it exactly, reporting the first line that differs.

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `classes.txt` | Every entry of `SCRIPT_CLASSES` (group, tag, direction, standard characters, and its blue characters with the bits of their zones), of `STYLE_CLASSES` (the index of its script and its feature) and of `STYLE_RANGES` (in hex). | `port__outline__autohint__style__tables_match_skrifa` |
| `styles.txt` | For each corpus font and face, the `GlyphStyleMap` of its glyphs in nominal mode, in best effort mode (the mode mln-rs uses), and in best effort mode for half its glyphs: the style classes in the order of their metrics, the metrics map, and the raw bits of the glyphs' styles as `<bits>*<run length>`, in hex. | `port__outline__autohint__style__styles_match_skrifa` |
| `fonts/autohint_cmap.ttf` | font-test-data's `AUTOHINT_CMAP`, which the ported unit tests read. The crate is not published: it is copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). | `port__outline__autohint__style__tests__glyph_styles` |
| `fonts/synth-ranges.ttf` | A font the oracle writes, of empty glyphs. Its `cmap` maps the first and last codepoint of every style range and their neighbors, 64 of them to glyphs that have another codepoint already, and three to glyphs past the font's last. | (in the corpus) |

The corpus (`corpus` in the test) is the fonts of
`crates/core/engine/tests/fixtures/`, three Noto Sans subsets of
`tools/render-test/testdata/assets/glyphs/`, and font-test-data fonts from this
package's and read_fonts' testdata. The unit tests' other fonts are
`../fonts/notoserif_autohint_shaping.ttf` and
`../../../read_fonts/testdata/model-font-01/fonts/ahem.ttf`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another skrifa or read-fonts
version, or when a font joins the corpus.
