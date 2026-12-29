# skrifa goldens: autohint-topo-09 (segments and edges)

What the topology analysis of skrifa 0.49.0's automatic hinter
(`outline::autohint::topo`, with read-fonts 0.46.0, overflow checks off as in
mln-rs's release builds) finds in outlines. The tests
`port__outline__autohint__topo__golden__*` in
`../../outline_autohint_topo_test.odin` give this package the same outlines and
metrics and compare every field of the segments and edges.

## Files

| File | What it holds |
| --- | --- |
| `fonts/notoserifhebrew_autohint_metrics.ttf`, `fonts/notoseriftc_autohint_metrics.ttf` | The `font-test-data` fonts skrifa's tests read as `NOTOSERIFHEBREW_AUTOHINT_METRICS` and `NOTOSERIFTC_AUTOHINT_METRICS`. The crate is not published: they are copied unchanged from the fontations repository (github.com/googlefonts/fontations) at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). The tests of the other autohint files read them too. |
| `fonts.txt` | Glyphs of those two fonts, of fonts of `crates/core/engine/tests/fixtures/` and of three Noto Sans subsets of `tools/render-test/testdata/assets/glyphs/`, spread over the glyphs that have a style, each analyzed with its style's metrics at 24 and 11 ppem. |
| `synthesized.txt` | Outlines the oracle makes, with random metrics and blue zones for each script group: staircases of near-axis runs, random polygons, strokes crowding a few positions, runs that turn back on themselves, stems, contours of one and two points, coordinates past 16 bits, an empty outline, points whose directions are random (segments that share a point join in every way), stacked strokes that share a side, and 1001 and 1002 one-point contours (the analysis gives up past 1001 segments). |

Each file is lines of space-separated fields, `-` for `None`:

- `outline <name> <units per em> <group> <orientation> <contours> <points>`:
  an outline (`ScriptGroup` in Rust order; 0 is clockwise, 1 counter
  clockwise), then its `c <first> <last>` contours and its
  `p <flags> <fx> <fy> <in_dir> <out_dir> <next_ix> <prev_ix>` points;
- `axis <dim> <top to bottom> <scale> <edge distance threshold> <y scale>
  <max width> <x_scale> <y_scale> <blues>`: what the analysis of one axis reads
  besides (the last three are of the `Scale` that `compute_blue_edges` takes),
  then its blue zones, `b <position> <overshoot> <zones>` of the unscaled blue
  and `<position> <overshoot>` (each scaled and fitted) `<active>` of the scaled
  one;
- `result <compute_segments' result> <major_dir> <segments> <edges>`, then the
  axis's `s` segments and `e` edges, their fields in Rust's order.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another skrifa version.
