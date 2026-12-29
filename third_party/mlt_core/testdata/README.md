# mlt_core goldens

What mlt-core 0.26.0, the version mln-rs's `Cargo.lock` pins, reads with its
`Parser` and `Layer::decode_all`, built with mln-rs's features (`decoding`, plus
`full-encoding` for the oracle's own writer). `decoder_model01_test.odin` reads
the same bytes through this package and compares the dumps below.

| File | What it holds | Test |
| --- | --- | --- |
| `cases.txt` | Hand-written edge cases (`bytes/`): empty input, zero, short and malformed size varints, unknown layer tags (among them tag `0x02`, the v2 layer, which mln-rs builds without), and tag `0x01` layers cut off or wrong in their name, extent, column count, column type and geometry; then layers mlt-core's `LayerWriter` encodes (`writer/<layer>/<config>`): the engine's test layer, a shared-dictionary layer, polygons with holes and multi-polygons, and a layer of every property kind with nulls and extremes over every geometry type, each under the four encoder configurations below, and two layers back to back. Each case is a `case <name> <bytes in hex>` line followed by its dump. | `port__decoder__model01__cases_decode_as_mlt_core` |
| `corpus.tsv` | Every `.mlt` mln-rs tracks (read in place), then `tiles/`: its size, then the line count and FNV-1a 64 hash of its dump. | `port__decoder__model01__corpus_decodes_as_mlt_core` |
| `mutations.tsv` | Eight mutations of each corpus file, chosen by xorshift64 seeded from the path's hash: the path, the op and its operands (`cut <n> 0`: the first n bytes; `set <i> <v>`: byte i becomes v; `del <i> 0`: byte i removed; `ins <i> <v>`: v inserted before byte i), then the line count and FNV-1a 64 hash of the mutated file's dump. | `port__decoder__model01__mutated_corpus_decodes_as_mlt_core` |
| `tiles/` | MVT fixtures of the render tests (`tools/render-test/testdata/style-spec/assets/tiles/`) that mlt-core's MVT import and encoder turn into MLT, `<tile>.<config>.mlt`, under the configurations `native-offline`, `native-4g` and `web-offline` (`EncoderConfig::from_profile` of `Native(Offline)`, `Native(Cellular4G)` and `Web(Offline)`) and `bench` (`Native(Offline)` with `Tessellation::Always` and without FastPFor). Corpus paths name them as `testdata/tiles/...`. | (corpus and mutations) |

## The dump

One line per event, in this order:

- `parse !<error>`, and nothing more, when `Parser::parse_layers` fails,
  else `parse ok <layer count> reserved <parser.reserved()>`;
- for each layer, `layer <i> tag01 <name> extent <e> bytes <size>
  <geometry> <properties> <ids> <metadata>` (its `LayerBytes`) or `layer <i>
  unknown tag <tag> len <length>`; then, from `decode_all` with one
  `Decoder` for the whole tile, `decode !<error>`, `unknown <tag> <length>`,
  or the decoded layer:
  - `features <n>`, `names <n>: <names>` (`iterate_prop_names`: a column's
    name, or a shared dictionary's prefix and suffix per item);
  - `id -`, or `id <feature count> <dense count>` and `ids <n>: <id|->...`;
  - `types <n>: <u8>...`, then `geometry_offsets`, `part_offsets`,
    `ring_offsets`, `index_buffer`, `triangle_offsets` and `vertices`, each
    `-` or `<n>: <values>`, and `layout <Debug>`;
  - per column `k`: a scalar column is `prop <k> <kind> <feature count>
    <dense count>` and `values <n>: <value|->...` (floats as the hex of
    their bits); a string column is `prop <k> str <feature count>`, for a
    dictionary-coded one `dict <n>: <entries>` and `codes <n>: <codes>`, then
    `values <n>: <=string|->...`; a shared dictionary is `prop <k>
    shared_dict <corpus length> <corpus>` and per item `item <n>:
    <start..end|->...`, the byte span of each value in the corpus;
- and after each layer `consumed <decoder.consumed()>`.

An error is its `Display` text. Names, strings and error texts keep
printable ASCII but `\` and write every other byte as `\xNN`. The hash is
FNV-1a 64 over each line followed by `\n`.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks, as mln-rs's release builds are.

The files need making again when mln-rs moves to another mlt-core version, or
mln-rs's tiles change; the tests' expected case and row counts change
with them.
