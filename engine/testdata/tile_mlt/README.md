# The MLT tiles of tile_mlt_test.odin

What mlt-core 0.29.0, the version mln-rs's `Cargo.lock` pins, writes for the two layers that the
tests of `crates/core/engine/src/tile/mlt.rs` encode with a `LayerWriter`. The Odin tests encode the
same layers with mlt_core's port of it; `port__tile__mlt__the_tests_tiles_encode_as_rust` checks
that they read the bytes Rust's tests read.

| File | Rust test | Encoder configuration |
| --- | --- | --- |
| `l.mlt` | `tile::mlt::tests::tile`, for `features_read_their_columns` | `EncoderConfig::from_profile(Profile::Web(Network::Offline))` |
| `places.mlt` | `tile::mlt::tests::shared_dict_children_share_one_corpus_and_group` | `EncoderConfig::from_profile(Profile::Native(Network::Cellular4G))` |

They are the rows `script engine`, `web-offline` and `script places`, `native-4g` of
`third_party/mlt_core/testdata/encode.tsv`, as bytes. `encoder05_README.md` there says what
that file holds.

`v2` holds layers of the experimental version 2 that the tests of its module `version_two`
encode, with `EncoderConfig::from_profile(Profile::Web(Network::Offline))` and
`WireVersion::V02`. The port has no encoder of that version: its tests, which run with
`MLN_ENGINE_MLT_V2`, read the files.

| File | Layer |
| --- | --- |
| `v2/relative.mlt`, `v2/flat.mlt`, `v2/sea.mlt`, `v2/high.mlt`, `v2/broken.mlt` | `version_two::lines` of the file's name, with the vertical axis that the tests give it: decimeters above the ground, none, tens of meters above sea level, decimeters and centimeters above it |
| `v2/outline.mlt` | The layer of `polygon_closure_repeats_the_height_and_keeps_the_triangle_indices`, with `Tessellation::Always` |

`digests.txt` holds what mln-rs's `tile/mlt.rs` reads from `every_kind.mlt` (a column of each kind
with absent values, the 8-bit integers stored as 32-bit ones, as a version 1 layer has no others,
every kind of geometry, layers that the encoder's profiles code differently) and from tiles of the
repository, as they are (case 0) and with one pseudorandom byte changed: one line per case, the
file, the case and the FNV-1a hash of a text of its layers, errors, types, ids, values, properties,
geometry, triangles and groups. `port__tile__mlt__tiles_read_as_rust_reads_them` writes the same
text and compares. The oracle is a Rust program that compiles mlt.rs as it is.
