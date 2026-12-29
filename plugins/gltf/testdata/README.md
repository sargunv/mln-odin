# gltf plugin goldens

What the Rust gltf plugin (`crates/plugins/gltf`, with glam 0.34.4 and serde_json 1.0.157, as mln-rs's `Cargo.lock` pins
them) makes of generated and damaged models. The `port__*__golden` tests of `glb_test.odin` replay every row through this
package and compare every result exactly.

Written by a Rust program, which builds the plugin's own sources.

Lines starting with `#` name the fields, which tabs separate. An outcome is `err <the error's text>`, or `ok` with the
numbers of vertices, indices, primitives, images and material names and an FNV-1a hash of all of them, of each
primitive's sampler state, of the encoded material names and of the model's bounds. Floats enter the hash by their bits,
every NaN alike.

- `generated.txt`: `parse_glb` over a GLB of the given JSON and BIN chunks. Three rows in five have one or two of their
  JSON's values replaced or removed.
- `cases.txt`: `parse_glb` over a GLB of the given JSON and BIN chunks, each a few edits of one document, on both sides of
  the parser's checks.
- `containers.txt`: `parse_glb` over whole small files, which differ in their headers and chunks.
- `assets.txt`: `parse_glb` over the models of `crates/plugins/gltf/render-tests/assets/models` with bytes overwritten.
- `large.txt`: `parse_glb` over meshes that the test builds from the seed as the oracle does, on both sides of the size
  at which a primitive is split.
- `wire.txt`: the decoders of `wire.rs` over whole, damaged and cut-off encodings.
