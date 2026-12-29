# mlt_core geometry encoder goldens

`encoder03.txt` holds what mlt-core 0.26.0, the version mln-rs's `Cargo.lock` pins, does with inputs of its
geometry encoder: staging geometries into `GeometryValues`, winding them as MVT does, and writing the v1
geometry column. Each case starts with a `case` line, followed by the results for its geometries:

| Lines | What they hold | Test |
| --- | --- | --- |
| `case <name> <geometries>` | the input: a count, then each geometry (below) | |
| `push plain\|tessellated => <values>` | `push_geom` of every geometry, in order, into `GeometryValues::default()` or `GeometryValues::new_tessellated()` | `port__encoder__geometry__staging_and_winding_match_mlt_core` |
| `wound => <geometries>` | `wound_geometry` of each geometry | the same |
| `write plain\|tessellated <config> => <bytes>` | `GeometryValues::write_to` of those staged values, into a fresh `Encoder` and `Codecs::default()` | `port__encoder__geometry__write_to_matches_mlt_core` |

A geometry is space-separated tokens: `pt x y`, `ln x0 y0 x1 y1`, `ls <coords>`,
`pg <polygon>`, `mpt <coords>`, `mls <n> <coords>..`, `mpg <n> <polygon>..`,
`gc <n> <geometry>..`, `rc minx miny maxx maxy` or `tr x0 y0 x1 y1 x2 y2`,
where `<coords>` is a count and that many `x y` pairs and `<polygon>` is a
ring count and each ring's `<coords>`, exterior first, as stored.

Staged values are the vector types (as their `u8`), geometry, part and ring
offsets, index buffer, triangle offsets and vertices, each comma-separated
decimals (`.` for an empty array, `-` for none), then the layout (`plain` or
`tessellated`).

A config is `native` (`Profile::Native(Network::Cellular4G)`), `offline`
(`Profile::Native(Network::Offline)`), `plain`, `morton` or `hilbert` (an
`Encoder::explicit` from `ExplicitEncoder::all(IntEncoder::varint())` with
that `vertex_buffer_type`) or `forced` (that encoder with a `force_stream`
that is always true, so that empty streams are written too). Bytes are `~` when empty, lowercase hex up to 512
bytes, else `#<len>:<FNV-1a 64 as 16 hex digits>`; an error is `!` and its
`Display` text. `!panic` is a panic: mlt-core's `expect` when a forced Morton
layout meets coordinates beyond the Morton range, where the Odin code returns
`Mlt_Error_Bad_Encoder_Data_Combination`, which the test requires.

The cases are hand-written edge cases (empty and degenerate geometries, rings
whose points all lie on a line, coordinates at the `i32` extremes, the `Line`,
`Triangle`, `Rect` and `GeometryCollection` variants), geometries from an xorshift64 generator over
three coordinate spans, of every kind and of chosen kinds together, and every layer of the render tests'
`counties-7-37-48.mlt`, `mlt/14/8717/5679.mlt` and `14-4357-6245.mlt` (under
`tools/render-test/testdata/style-spec/assets/tiles/`), decoded.

`encoder03_stager.txt` covers the vertex-sorting and tracking modes of the
crate-private `GeometryStager`. Its cases are in the same form, each followed by

    stage sort|track|sort-track => <values> <moves>

which `port__encoder__geometry__vertex_sorting_and_tracking_match_mlt_core`
checks: the staged values, and for each geometry, separated by `;`, the source
position of each stored vertex (`-` when every vertex kept its place), or `~`
for no geometries. It repeats the edge cases, generated geometries and one of
the tiles, and adds `MultiPoint`s of up to 150 points over five coordinate
spans, since their stored order is a nearest-neighbour walk over a grid.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug assertions or overflow checks, as
mln-rs's release builds are. It calls only mlt-core's public API (with the `__private` feature).
