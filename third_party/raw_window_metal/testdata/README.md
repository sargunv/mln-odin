# raw_window_metal goldens

What raw-window-metal 1.1.0, the version mln-rs's `Cargo.lock` pins, leaves
in Core Animation's layers. The test
`port__observer__layers_follow_their_root_as_raw_window_metal` in
`observer_darwin_test.odin` replays each case's steps with this package and
compares the state after each step with the file's, as text.

| File | What it holds |
| --- | --- |
| `layers.tsv` | One step per line, `<case>\t<step>\t<state>`, in the oracle's order. A case starts with a `root calayer` or `root metal` step and goes on with `Layer::from_ca_layer` of the root (`adopt`) or of the top `Layer`'s own layer (`adopt_top`), `Layer` clones and drops, `removeFromSuperlayer` of the top layer, and the root's `contentsScale`, `bounds`, `frame`, `position` and `anchorPoint` setters (zero, fractional, negative and large values). The state is the top `Layer`'s (else the root's first sublayer's): `pre_existing`, whether it is the root, the root's sublayer count, whether it is attached to the root, and its bounds, position, frame and contents scale, floats as Rust's `{:?}` prints them. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another raw-window-metal
version. The steps live in the oracle's `cases()`; the Odin test reads them from
`layers.tsv`.
