# mlt_core MVT import goldens

What mlt-core 0.26.0, the version mln-rs's `Cargo.lock` pins, makes of MVT
tiles with `mvt::mvt_to_tile_layers` and `mvt::mvt_to_feature_collection`,
built with the features mln-rs builds it with (`decoding`, plus
bench-snapshot's `full-encoding`). `convert_mvt_decode_test.odin` converts the
same bytes through this package and compares the dumps below.

| File | What it holds | Test |
| --- | --- | --- |
| `mvt_cases.txt` | Hand-built tiles: empty and unreadable bytes, a layer of every value type with extreme values, one-column layers whose kinds widen or clash (and floats written as strings), malformed tags (among them the first key and value index past each table), column order and repeated keys (one repeated with a null), an unsigned value of exactly `i64::MAX` in a signed column, zero, missing and maximal extents, missing names, layer versions 0 to 4, a bad second layer, duplicate layer names, and point, line and polygon command streams, valid and broken. Each case is a `case <name> <bytes in hex>` line followed by its dump. | `port__convert__mvt__decode__cases_convert_as_rust` |
| `mvt.tsv` | Every `.mvt`, `.vector.pbf` and `osm/*.pbf` tile mln-rs tracks (read in place): its size, the dump's first `tile_layers` and `features` lines, then the dump's line count and FNV-1a 64 hash. | `port__convert__mvt__decode__corpus_converts_as_rust` |
| `mvt_mutations.tsv` | Eight mutations of each corpus tile, chosen by xorshift64 seeded from the path's hash: the path, the op and its operands (`cut <n> 0`: the first n bytes; `set <i> <v>`: byte i becomes v; `del <i> 0`: byte i removed; `ins <i> <v>`: v inserted before byte i), then the line count and FNV-1a 64 hash of the mutated tile's dump. | `port__convert__mvt__decode__mutated_corpus_converts_as_rust` |

## The dump

- `tile_layers !<error>` when `mvt_to_tile_layers` fails, else `tile_layers
  ok <layer count>` and per layer `layer <i> <name> extent <e> columns <n>
  features <n>`, per column `column <j> <name> <PropKind Debug>`, and per
  feature `feature <k> id <id|-> geom <geometry> props <value>...`;
- `features !<error>` when `mvt_to_feature_collection` fails, else `features
  ok <n> type <type>` and per feature `feature <k> type <type> id <id|-> z
  <count|-> geom <geometry> props <JSON>`, the JSON being
  `serde_json::to_string` of its properties.

A geometry is `point(x,y)`, `multipoint(x,y x,y)`, `linestring(x,y ...)`,
`multilinestring((...)(...))`, `polygon((exterior)(interior)...)`,
`multipolygon(((...))((...)))`, or `other` for the kinds MVT never decodes
to. A value is `<kind>:<payload>`, `<kind>:none` for a null: integers in
decimal, `bool` as `true`/`false`, floats as the hex of their bits and
strings as the hex of their UTF-8 bytes. Names, types and error texts (their
`Display`) keep printable ASCII but `\` and write every other byte as
`\xNN`. The hash is FNV-1a 64 over each line followed by `\n`.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks, as mln-rs's release builds are.

The files need making again when mln-rs moves to another mlt-core version; the
tests' row counts change with the corpus.
