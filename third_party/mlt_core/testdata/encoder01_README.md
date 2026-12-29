# mlt_core encoder vocabulary goldens

`encoder01.txt` holds what mlt-core 0.26.0, the version mln-rs's `Cargo.lock`
pins, makes of a corpus of inputs to the encoder's vocabulary (property kinds,
rings, layers, curve parameters, staged ids), one `<call> => <result>` line
each:

| Lines | What they hold | Test |
| --- | --- | --- |
| `coerce <value> <kind> => <value>` | `PropValueRef::coerce` of 74 values (every kind's extremes, floats from subnormals to infinities and NaN, strings) to each of the 10 `PropKind`s | `port__tile__coerce_matches_mlt_core` |
| `ring <x:y,...> => <n>` | `stored_ring_len` of open, closed and degenerate rings | `port__tile__stored_ring_len_matches_mlt_core` |
| `layer <step> => ok\|!<error>` | a fixed script of `TileLayer::new`, `add_property`, `push_feature`, `TileLayer::builder` and `TileFeature::set_property` calls, each step's result or error text | `port__tile__layer_checks_match_mlt_core` |
| `curve <v,...> => <shift> <bits>` | `CurveParams::from_vertices` | `port__encoder__model__curve_params_match_mlt_core` |
| `staged_id <ids> => <id>` | `StagedId::from_optional`: the variant, its presence bits and its values | `port__encoder__id__staged_id__from_optional_matches_mlt_core` |
| `profile <name> => <settings>` | `EncoderConfig::from_profile` of every `Profile`, and a config every `with_*` setter changed | `port__encoder__model__profiles_match_mlt_core` |
| `unknown <tag> => ok\|!<error>` | `EncodedUnknown::new` | `port__encoder__model__encoded_unknown_new_matches_mlt_core` |
| `unknown_bytes <tag>:<n> => <data>` | `EncodedUnknown::write_to` of `n` bytes, `7 * i` each | `port__encoder__unknown__write_to_matches_mlt_core` |
| `staged_layer <name> <extent> <features> <ids> <columns> => ok\|!<error>` | `StagedLayer::new`: its name, extent, feature count and column name checks, and every `StagedProperty` variant's feature count | `port__encoder__model__staged_layer_new_matches_mlt_core` |
| `id_bytes <encoder> <ids> => <meta> <data>\|!<error>` | `StagedId::write_to` of `from_optional`'s ids, with the encodings picked automatically (`auto`, the default profile) or by `ExplicitEncoder::for_id` (`<logical>:<physical>`) | `port__encoder__id__staged_id__write_to_matches_mlt_core` |

A value is `<kind>:<payload>` or `<kind>:none` for a null: integers in
decimal, `bool` as `true`/`false`, floats as the hex of their bits, and
strings as the hex of their UTF-8 bytes (so `str:` is the empty string). An
id list is `.` when empty, else comma-separated ids with `-` for a null.
Encoded bytes are hex, `.` for none. In a `staged_layer` line `<ids>` is a
count or `.` for no column, `~` is an empty name, and a column is
`<name>:<kind>:<features>`, or `<prefix>:dict:<suffix>|<suffix>:<features>`
for a shared dictionary. An error is its `Display` text.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks, as mln-rs's release builds are.

The files need making again when mln-rs moves to another mlt-core version; the
tests' line counts change with the corpus.
