# mlt_core property encoder and sort goldens

`encoder04.txt` holds what mlt-core 0.26.0, the version mln-rs's `Cargo.lock`
pins, and the hilbert_2d 1.1.0 and union-find 0.4.4 crates do with inputs of the
Hilbert curve, the feature sorts, the shared-dictionary grouping of string
columns and the union-find under it, and the bytes one property column writes.

| Lines | What they hold | Test |
| --- | --- | --- |
| `xy2h <variant> <order> <x> <y> => <h>` | `hilbert_2d::u32::xy2h_discrete` | `port__codecs__hilbert__matches_mlt_core` |
| `h2xy <variant> <order> <h> => <x> <y>` | `hilbert_2d::u32::h2xy_discrete` | the same |
| `key <x> <y> <shift> <bits> => <key>` | `hilbert_sort_key` | the same |
| `bounds <min> <max> => <shift> <bits>` | `hilbert_curve_params_from_bounds` | the same |
| `layer <name> <n>`, then `n` lines `f <id> <geometry>`, then `params => <shift> <bits>` and one `sort <strategy> => <order>` per strategy | a layer of those features (`-` for no id), its `TileLayer::curve_params`, and the feature order `TileLayer::sort` leaves under `unsorted`, `morton`, `hilbert`, `id` and `chain`, as comma-separated stored indices (`.` for none) | `port__encoder__sort__matches_mlt_core` |
| `strings <name> <k> <n>`, then `k` lines `c <name> <values>`, then `groups => <groups>` | `k` string columns of `n` features, and the shared dictionaries `stage_tile(tile, Unsorted, true, false)` stages from them: each `prefix:i,j,..` lists the columns of one dictionary, owner first (`.` for none) | `port__encoder__property__shared_dict_grouping_matches_mlt_core` |
| `prop <config> <n> <spec> => <meta> <data>` | the meta and data bytes the column adds to a layer of `n` points at the origin under `config` (`!` when encoding fails) | `port__encoder__property__write_prop_matches_mlt_core` |
| `uf <n> <a-b,..> => <joined> <roots> <sizes>` | a `QuickUnionUf<UnionBySize>` of `n` keys after those unions: `1` for each that joined two sets, else `0`, then each key's root (found from the largest key down) and its set's size | `port__union_find__matches_union_find` |

A geometry is space-separated tokens: `pt x y`, `ls <coords>`, `pg <polygon>`,
`mpt <coords>`, `mls <n> <coords>..`, `mpg <n> <polygon>..`, `ln x0 y0 x1 y1`,
`gc <n> <geometry>..`, `rc minx miny maxx maxy` or `tr x0 y0 x1 y1 x2 y2`, where
`<coords>` is a count and that many `x y` pairs and `<polygon>` is a ring
count and each ring's `<coords>`, exterior first.

A string (a column name, prefix, suffix or value) is `~` when empty and its
UTF-8 bytes in lowercase hex otherwise; value lists are comma-separated, with
`-` for a null.

A property spec is a kind and a hex name, then the values: `bool`, `i8`,
`i32`, `u32`, `i64`, `u64`, `f32`, `f64` (floats as their bit patterns in hex)
and `str`, or the `opt` form of a kind (`optbool`, `optu8`, ...), whose list
holds `-` for a null; or `dict <prefix> <k>` followed by `k` pairs of a suffix
and that child's values. A config is one of `plain`, `dict`, `fsst`,
`fsstdict`, `frontdict` or `fsstfrontdict` (an `Encoder::explicit` from
`ExplicitEncoder::all_with_str(IntEncoder::varint(), <that encoding>)`),
`native` (`Profile::Native(Network::Cellular4G)`), `offline`
(`Profile::Native(Network::Offline)`) or `nofsst` (`native` with
`with_fsst(false)`). Bytes are `~` when empty, lowercase hex up to 2048
bytes, and `#<len>:<fnv-1a 64>` beyond.

Inputs are random (a fixed xorshift seed) plus every layer of four real tiles
in `testdata/tiles/` (their `native-offline` encodings, truncated to the
first 120 features), and hand-written ones: curve orders past the highest,
layers of the geometries only a `TileLayer` holds (`Line`, `Triangle`, `Rect`,
`GeometryCollection`), column names whose common prefix ends inside a
character, and string columns at the edges of the FSST choice (its 2048 bytes
and its probe of the first 256 distinct strings).
