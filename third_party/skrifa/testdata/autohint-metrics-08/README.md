# skrifa goldens: autohint-metrics-08 (the automatic hinter's metrics)

What the `outline::autohint::metrics` module of skrifa 0.49.0 (with
read-fonts 0.46.0), built with overflow checks off as in mln-rs's release
builds, measures, scales and computes. The golden tests in
`../../outline_autohint_metrics_corpus_test.odin` build the same text through
the Odin code and compare the whole of it, reporting the first line that differs.

| File | Inputs | Results | Test |
| --- | --- | --- | --- |
| `fonts.txt` | nineteen fonts, each at its default location and, for a variable font, at `wght=700`: the fonts of `crates/core/engine/tests/fixtures/`, three Noto Sans subsets of `tools/render-test/testdata/assets/glyphs/`, and font-test-data's autohinter fonts, a variable CFF2 and `glyf` font, a Type 1 font and one with a symbol map | per font, its units per em and whether its map is a symbol map; per style class, `compute_unscaled_style_metrics` for both `QuirksMode`s (`aot` only where it differs) and `scale_style_metrics` at 24 and 11 ppem. A class without widths and blues is one line, `unmeasured` | `port__outline__autohint__metrics__corpus_fonts_match_skrifa` |
| `outlines.txt` | 48 fonts of random outlines, behind a context the oracle and the test both implement | a hash of each glyph's points, then the metrics of five style classes and of a synthesized class of each script group. Together with `fonts.txt` this reaches every line of `compute_default_blues` and `compute_cjk_blues` but the `continue`s for a glyph without a usable contour or, in the long zone search, without a second x | `port__outline__autohint__metrics__synthesized_outlines_measure_as_skrifa` |
| `synthesized.txt` | 300 random `UnscaledStyleMetrics` and `Scale`s | the inputs, and `scale_style_metrics` for both `QuirksMode`s | `port__outline__autohint__metrics__synthesized_metrics_scale_as_skrifa` |
| `helpers.txt` | tables of edge values | `fixed_mul`, `fixed_div`, `fixed_mul_div`, `pix_round`, `pix_floor`, `sort_and_quantize_widths`, `satisfies_min_long_segment_len`, the `BlueZones` predicates, `Scale::new` and `ScaleFlags::contains` | `port__outline__autohint__metrics__helpers_match_skrifa` |

Lines of metrics:

- `u<dim> <edge_distance_threshold> <standard_width> <is_extra_light>
  [<widths>] (<position> <overshoot> <ascender> <descender> <zones>)...` for an
  unscaled axis;
- `scale <flags> <x_scale> <y_scale> <x_delta> <y_delta> <size's bits>
  <units_per_em>`, then `s<dim> <scale> <delta> <width metrics, as above>
  [<scaled>/<fitted>...] (<position> <overshoot> <zones> <is_active>)...` per
  axis, each width and position as `<scaled>/<fitted>`, for scaled metrics.

Random inputs come from splitmix64 with a fixed seed on both sides.

## Oracle

The Rust program that wrote these files is not in this tree.

The files need making again when mln-rs moves to another skrifa or read-fonts
version, or when a font joins the corpus.
