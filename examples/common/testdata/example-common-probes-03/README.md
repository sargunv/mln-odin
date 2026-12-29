# Lab showcase goldens

What the Rust showcases open-now, roof-gallery, starfield, street-names,
true-width and weather of `examples/common/src/lab/probes` build and do, for the
`port__lab__probes__*` tests of `lab_probes_test.odin`.

Written by a Rust program, which compiles the Rust files with stand-ins for the
Lab and the engine (on macOS on Apple silicon, whose libm the sines of the roof
gallery and the Mercator scales of true-width come from).

- `styles.jsonl`: a line each, the styles of starfield, roof-gallery, true-width
  and street-names, then weather's layers, all with their first settings.
- `replay.txt`: a session of each showcase. A line `> <call>` is a call, its
  parts separated by tabs; the lines after it are what the call did: the calls
  on the showcase's context, and for `controls` the ones that differ from those
  shown before. `load_style` has the style's length and FNV-1a hash. The images
  of 1x1 are stand-ins for ones that starfield decodes.

The starfield's `gradient` and `angle` controls in `replay.txt`, and the colors of an
unknown gradient, follow
`upstream/examples/common/src/app/demos/starfield.rs`: they were edited, not
written by that program.
