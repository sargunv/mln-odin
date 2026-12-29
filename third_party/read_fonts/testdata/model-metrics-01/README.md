# read_fonts font metrics goldens

What read-fonts 0.47.0's font metrics (`model::metrics`: `Metrics`, `StyleMetrics`, `GlyphMetrics`,
their scaled views and the scales `ScaleF32` and `Scale26Dot6`) measure, built as `../README.md` says
(default features and `type1`, overflow checks off; 0.46.0 for `system-fonts.sha256` and `scales.txt`). The golden tests in `../../model_metrics_glyph_test.odin` build
the same text through this package and compare it exactly.

Fixed-point values are the decimal of their bits, `f32` values the hex of theirs (`NaN` for any NaN), and
`-` stands for `None`.

## Files

| File | What it holds | Test |
| --- | --- | --- |
| `<font>.model-metrics.txt` | For each font of the shared corpus (`../README.md`), each font of `other_fonts` (fonts under `../`) and the engine's `tests/fixtures/bare.cff`: every face (at most 16), at its default location and, with axes, at -1, 0.3 and 1 on every axis and at 0.5 and -0.5 on alternate ones. Each location gives the font's metrics, its resolved line and its style metrics; the same through four scales; then runs over the first 500 glyphs, the last one and three past the end. A run gives the horizontal and vertical advance, the vertical origin and the ink extents of its first few glyphs and of those past the end, and an FNV-1a 64 of every glyph's line. The runs are: each scale's with the font's own line and ink, with a supplied line, and with a supplied line and ink; the exact measurements; the `f32` ones, asked for one at a time; and the extents under eight other source orders. | `port__model__metrics__fonts_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.model-metrics.txt` for each macOS font (`../README.md`). | `port__model__metrics__fonts_match_read_fonts` |
| `scales.txt` | Both scales over twelve sizes (separate axes, negative, zero, huge, infinite and NaN sizes, an em of zero): `ppem`, `scale_x` and `scale_y` of edge values, `scale_glyph_extents` and `scale_rect`; each scale's `half`, `add` and `sub` over edge values; and `GlyphExtents::from` of boxes with corners in every order, NaN included. | `port__model__metrics__scales_match_read_fonts` |
| `mutants.txt` | For each font of `mutant_fonts`, the FNV-1a 64 of the same dump of 48 mutants: the font cut short, or with one to four bytes overwritten, half of them near the start of a table (`mutant` in the oracle's `src/lib.rs`, `golden_mutant` in `../../golden.odin`). | `port__model__metrics__mutants_match_read_fonts` |
| `fonts/synth-varied-metrics.ttf`, `fonts/synth-varied-ink.ttf` | Variable fonts the oracle writes, whose advances and origins vary by `gvar` alone: one states every metric a font can, each with a delta of its own in `MVAR`; the other only a line shorter than its ink. | `port__model__metrics__fonts_match_read_fonts` |
| `fonts/synth-negative-width.pfa` | A Type 1 font with a glyph whose width is negative. | `port__model__metrics__fonts_match_read_fonts` |
| `fonts/negative_var_advances.ttf` | `font-test-data`'s `NEGATIVE_VAR_ADVANCES`, a synthetic font. The crate is not published: it is copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). | `port__model__metrics__glyph__tests__negative_varied_advances_are_clamped_before_scaling` |

The unit tests' other `font-test-data` fonts are in `../model-font-01/fonts/`, `../model-font-02/fonts/`,
`../model-bitmap-01/fonts/`, `../model-charmap-01/fonts/`, `../model-color-01/fonts/`,
`../model-varc-01/fonts/`, `../cff-01/`, `../cff-02/` and `../type1-01/`; the test file names each. The
fonts of `font-test-data`'s `extended` module are built by the test file, which ports that module.

A macOS system font that is missing, or whose hash differs, is skipped by the test.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the corpus or
`other_fonts`.
