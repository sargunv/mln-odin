# read_fonts color glyph goldens

What read-fonts 0.46.0's color glyph model (`model::glyph::color`: `src/model/glyph/color.rs` with
`color/{bounds,decycler,instance,traversal}.rs`) resolves, paints and measures, built as `../README.md` says
(default features, overflow checks off). The `port__model__glyph__color__*` tests of
`../../model_glyph_color_test.odin` build the same text through this package and compare it exactly.

A dump gives, for each color glyph at a location, the `COLR` versions that have it and, for each version, its
clip box, its ink extents (or read-fonts' Display text of the error) and three paints: `paint` into a sink that
overrides `fill_glyph` and `pop_layer`, `defaults` into one that keeps the default `fill_glyph` and overrides
`pop_layer_with_mode`, and `caching` into one that answers for nested color glyphs itself (painted for ids
divisible by 4, an error for the next id, a traversal for the rest). A paint's line gives the number of
operations, the FNV-1a 64 of their text and the result; `paint` lists up to 200 operations in full, except in the
dumps marked *brief*. Floats are their IEEE bits; every NaN is `nan`.

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `test_glyphs-glyf_colr_1.ttf.color.txt`, `test_glyphs-glyf_colr_1_variable.ttf.color.txt`, `test_glyphs-glyf_colr_1_no_cliplist.subset.ttf.color.txt`, `noto_color_emoji_flags.ttf.color.txt` | Every glyph of the font at its default location (brief for the emoji flags). | `static_font_matches_read_fonts`, `variable_font_matches_read_fonts`, `font_without_clip_boxes_matches_read_fonts`, `emoji_flags_match_read_fonts` |
| `test_glyphs-glyf_colr_1_variable.ttf.locations.txt` | The glyph sets and locations read-fonts' `color/traversal_tests.rs` paints, in its order; then every glyph with every axis at the normalized coordinates -1, -0.3, 0.6 and 1 (brief). | `variable_font_locations_match_read_fonts` |
| `synth-paints.ttf.color.txt` | Every color glyph of the synthesized font at its default location and at those four coordinates. | `synthesized_paints_match_read_fonts` |
| `mutants.txt` | For 96 seeds, the variable font with one to eight bytes of its `COLR` table overwritten: the FNV-1a 64 of its brief dump at the default location and with every axis at 0.6. | `mutants_match_read_fonts` |
| `corpus.txt` | The fonts of the shared corpus (`../README.md`) but the macOS ones, each face of each: none has a `COLR` table. | `corpus_matches_read_fonts` |
| `fonts/test_glyphs-glyf_colr_1.ttf`, `fonts/test_glyphs-glyf_colr_1_variable.ttf`, `fonts/test_glyphs-glyf_colr_1_no_cliplist.subset.ttf` | The `font-test-data` fonts `COLRV0V1`, `COLRV0V1_VARIABLE` and `COLRV1_NO_CLIPLIST` that the Rust tests read. The crate is not published: they are copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). The tests also read `NOTO_COLOR_EMOJI_FLAGS` in `../model-charmap-01/fonts/` and `VAZIRMATN_VAR` in `../model-font-01/fonts/`. |  |
| `fonts/linear_gradient_rect_colr_1.ttf` | The `font-test-data` font `COLR_GRADIENT_RECT` that the Rust test of `src/tables/cpal.rs` reads, copied the same way from tag `read-fonts-v0.47.0`. |  |
| `fonts/synth-paints.ttf`, `fonts/synth-paints.cases.txt` | A font the oracle writes: the outlines of `COLRV0V1` under one variation axis and a `COLR` table whose glyphs each check one case, listed by glyph id in the text file. They cover each transform and gradient, plain and variable, with each extend mode (one unknown); missing, coincident, unordered and out-of-range stops; every composite mode and two unknown ones; clip boxes that are plain, variable, reversed and without area, width or height; variation indices the store lacks or that wrap; broken paints in each position; cycles; and depth and node counts on both sides of the limits. |  |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

Rotations and skews go through macOS's `sinf`, `cosf` and `tanf`, so the files can only be made on macOS. They
need making again when mln-rs moves to another read-fonts version, or when a font joins the corpus.
