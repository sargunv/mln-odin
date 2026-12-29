# mlt_core layer encoder goldens

What mlt-core 0.29.0, the version mln-rs's `Cargo.lock` pins, writes for whole
layers. `encoder_test.odin` encodes the same layers and compares the bytes.

| File | What it holds | Test |
| --- | --- | --- |
| `encode.tsv` | layers mln-rs feeds the encoder, under the configurations its tests and bench-snapshot use: one row per case and configuration | `port__encoder__scripts_encode_as_rust`, `port__encoder__tiles_encode_as_rust__part_<n>` |
| `encoder05.txt` | hand-written and random layers, under every profile and setting, and staged under explicit encoders | `port__encoder__layers_encode_as_rust`, `port__encoder__staged_layers_encode_as_rust` |

Every layer but the `staged` ones is encoded twice, with `TileLayer::encode` and, feature by
feature, through a `LayerWriter`: the oracle asserts that both give the same bytes, and the tests
compare both with the golden.

## encode.tsv

Tab-separated: the case, the configuration, the length in bytes, the SHA-256
and, under 512 bytes, the bytes in lowercase hex (`~` for none), else `-`. A
failure is `!` and the error's `Display` text in place of the last three. A
case is:

- `script <name>`: `engine` and `places` are the layers of the engine's
  `tile/mlt.rs` tests, `roads` the one of its `layer/filter_groups.rs`,
  `mesh` the one builtins' `fill/mesh_test.rs` encodes, and `dict-*` two string
  columns at the edges of the check that a shared dictionary of more than
  100,000 bytes saves a twentieth of them;
- `tile <path>#<i>`: layer `i` that `mvt_to_tile_layers` reads from an MVT
  tile under `tools/render-test/testdata/` (read in place; a later copy of the
  same tile, and a file that is not a tile, have no rows).

The four configurations every case runs are the profiles the engine's and
builtins' tests use and bench-snapshot's
(`native-offline+always+nofastpfor`). Tiles of at most 24 KiB also run the
other profiles and the feature sorts.

## encoder05.txt

- `layer <name> <extent> <columns> <features>` starts a layer, followed by its
  columns, `p <kind> <name>`, and its features, `f <id> <values> <geometry>`.
- `encode <configuration> => <bytes>` is that layer encoded.
- `staged <sort> <shared> <tessellate> <encoder> => <bytes>` is
  `stage_tile(layer, <sort>, <shared>, <tessellate>)` (`1` for true),
  `encode_into` that encoder and `into_layer_bytes`. An encoder is a
  configuration, `id:<int encoder>` (`ExplicitEncoder::for_id`) or
  `str:<string encoding>` (`ExplicitEncoder::all_with_str` with
  `IntEncoder::varint()`).

A string is `~` when empty, else its UTF-8 bytes in lowercase hex. An id is
`-` for none. Values are comma-separated, one per column (`.` for no columns):
`-` for a null, integers in decimal, a `bool` as `0` or `1`, and floats as
their bits in hex. A geometry is `pt x y`, `ls <coords>`, `pg <polygon>`,
`mpt <coords>`, `mls <n> <coords>..` or `mpg <n> <polygon>..`, where
`<coords>` is a count and that many `x y` pairs and `<polygon>` is a ring
count and each ring's `<coords>`, exterior first, as stored.

Bytes are `~` when empty, lowercase hex up to 512 bytes, else `#<len>:<FNV-1a
64 as 16 hex digits>`; an error is `!` and its `Display` text.

The hand-written layers are empty layers, `i32` extremes, the buildings and
the lake of mlt-core's `tests/tessellation_auto.rs`, a polygon with enough
holes that its triangles are stored on 4G but not on 3G, 8-bit columns
with ids in descending order, ponds whose triangles would pay on 5G in another
order than the source's, which alone decides on them, and string columns long enough for FSST, alone
and in two shared dictionaries with one prefix. The random ones come from an xorshift64
generator: each kind of geometry alone and mixed, over four coordinate spans,
with empty geometries, null, constant, narrowable and full-width columns, and
string columns alike enough to share a dictionary.

## Configurations

`<profile>[+<setting>..]`: a profile is `native-offline`, `native-3g`,
`native-4g`, `native-5g` (`Profile::Native`), `web-offline`, `web-4g`
(`Profile::Web`), `min-size`, `diffable` or `fast`. The settings apply left to
right: `off` and `always` (`with_tessellation`), `gljs`
(`Tessellation::Auto(Client::GlJs, Network::Offline)`), `morton`, `hilbert`,
`id`, `chain` and `vsort` turn a sort on; `nofsst`, `nofastpfor` and
`noshared` turn a codec off.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug assertions or overflow
checks, as mln-rs's release builds are. It calls only mlt-core's public API (with the `__private`
feature).

The files need making again when mln-rs moves to another mlt-core version or the render tests' tiles
change; the tests' expected line counts change with them.
