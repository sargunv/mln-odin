# Lab showcase goldens

What the Rust showcases of `examples/common/src/lab/probes` build, for the
`port__lab__probes__*` tests of `lab_probes_image_effects_test.odin`.

Written by a Rust program, which compiles the Rust files with stand-ins for the
crates they use (on macOS on Apple silicon: the offset rings come from its
libm).

- `styles.jsonl`: a style a line. Six of image-effects, with the look, spread
  and atmosphere that its test lists, then each scene of heat-spread, with a
  constant radius and with one by feature.
- `landmarks_assets_cases.txt`: an Open Landmarks assets document a line, good
  and bad, one of them empty.
- `landmarks_assets.txt`: what `parse_assets_channel` makes of each with the
  attribution `Fallback`: `channel <attribution>`, the source and the clip
  source, a line each, or `error <message>`.
- `replay.txt`: a session of each showcase. A line `> <call>` is a call, its
  parts separated by tabs; the lines after it are what the call did: the calls
  on the showcase's context, what `fetched` and `failed` returned, and for
  `controls` the ones that differ from those shown before. `load_style` has the
  style's length and FNV-1a hash.
