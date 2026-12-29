# geojson goldens

What geojson 1.0.0 does with each input over serde_json 1.0.154 (features
`preserve_order`, `float_roundtrip`), at the versions mln-rs's `Cargo.lock`
pins (serde 1.0.229). The tests in `geojson_test.odin` compare this package
against them.

Texts are escaped to fit a TSV field: `\` as `\\`, tab as `\t`, line feed as
`\n`, carriage return as `\r`. An outcome is `ok <output>` (compact
`serde_json::to_string` of what was read) or `err <category> <text>`
(serde_json's `classify()` as `io`, `syntax`, `data` or `eof`, and the
error's `Display`).

| File | What it holds | Test |
| --- | --- | --- |
| `cases.tsv` | Generated inputs: non-object and malformed text, the `type` member in each form serde's enum reading takes (`"Name"`, `{"Name": null}`, wrong values) and in each position, coordinates of every depth and shape for each geometry type, geometry collections, `bbox`, `id`, `geometry` and `properties` values, foreign members, members named twice, escaped keys, positions on later lines, nesting around serde_json's recursion limit, every prefix of two documents, and 240 corruptions of four ASCII documents (escapes included): one to three random edits, each a byte replaced by a JSON-significant or arbitrary ASCII byte, a byte deleted, or a span repeated. A `case <name> <input>` line starts each case; the lines after it give, per mode, the outcome of reading the input as `GeoJson`, `Geometry`, `Feature` and `FeatureCollection`: `str:` is `serde_json::from_str`, `from_str:` the type's `FromStr` (category `other` for an error that is not `MalformedGeoJson`), `value:` `Deserialize` from the input's `serde_json::Value` (only when the input reads as one). `<mode> same <earlier mode>` repeats an earlier mode's outcome. | `port__geojson__cases_read_as_geojson` |
| `corpus.tsv` | Every `*.json` and `*.geojson` file `git ls-files` lists in mln-rs that serde_json reads (read in place by the test), and the inline `data` object of each entry of its `sources` (`source:<name>`): the outcome of reading it as a `GeoJson` from its text and from its `Value`, an output written as its length and FNV-1a 64 hash. | `port__geojson__repository_corpus_reads_as_geojson` |
| `conversions.tsv` | geojson's `geo_types` conversions (`From<&geo_types::Geometry<f64>> for GeometryValue`, `TryFrom<Geometry> for geo_types::Geometry<f64>`), every `f64` dumped as its 16 hex digit bit pattern. `from <name> <geo_types geometry> <GeometryValue>`: a geo-types 0.7.21 geometry built by its constructors (every kind, `Rect`, `Triangle` and `Line` among them) and the value it converts to. `case <name> <input>` and its `geometry <i> <outcome>` lines: generated GeoJSON inputs and the inputs of `cases.tsv` that read as `GeoJson`, each geometry (the geometry, the feature's, or each feature's that has one) converted to `geo_types` and back, as `ok <geo_types> <GeometryValue>`, or `panic <len> <message> -` where geojson indexes a position of `len` numbers out of bounds (the Odin code's `Error_Position_Too_Short`). `corpus <path> <kind> <i> <outcome>`: the same for every geometry of the files and sources `corpus.tsv` reads, the dumps written as their length and FNV-1a 64 hash. | `port__conversion__geo_types_cases_convert`, `port__conversion__geojson_cases_convert`, `port__conversion__repository_corpus_converts` (`conversion_to_geo_types_test.odin`) |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when a JSON file of mln-rs changes (the
corpus test then fails on it) or when mln-rs moves to another geojson or
serde_json version.

`conversions.tsv` comes from another Rust program that is not in this tree
(geojson 1.0.0 with geo-types 0.7.21), which takes its inputs from this
directory's `cases.tsv`.
