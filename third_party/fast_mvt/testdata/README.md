# fast_mvt goldens

What fast-mvt 0.8.1, the version mln-rs's `Cargo.lock` pins, reads with its
lazy reader (`MvtLazyReader`, `MvtLazyLayer`, `MvtLazyFeature`,
`MvtPropertyIter`), built with mln-rs's features: only `reader`, over buffa
0.9.2 without default features. `golden_test.odin` reads the same bytes
through this package and compares the dumps below.

| File | What it holds | Test |
| --- | --- | --- |
| `cases.txt` | Hand-written edge cases: the tiles of fast-mvt's own reader tests (`test/`), the tile message (`tile/`), layer names, versions, extents and keys (`name/`, `version/`, `extent/`, `keys/`), value messages (`value/`), feature messages with ids, geometry types and packed fields split over records, malformed, too long or of the wrong wire type (`feature/`), unknown fields and groups up to and past the recursion limit at every level; then 600 pseudo-random protobuf-shaped tiles, some cut, changed, shortened or lengthened by a byte (`random/`, xorshift64). Each case is a `case <name> <bytes in hex>` line followed by its dump. | `port__golden__cases_read_as_fast_mvt` |
| `corpus.tsv` | Every `.mvt`, `.pbf` and `.tile` mln-rs tracks (vector tiles, glyph PBFs and a raster tile, read in place): its size, then the line count and FNV-1a 64 hash of its dump. | `port__golden__corpus_reads_as_fast_mvt` |
| `mutations.tsv` | Eight mutations of each corpus file, chosen by xorshift64 seeded from the path's hash: the path, the op and its operands (`cut <n> 0`: the first n bytes; `set <i> <v>`: byte i becomes v; `del <i> 0`: byte i removed; `ins <i> <v>`: v inserted before byte i), then the line count and FNV-1a 64 hash of the mutated file's dump. | `port__golden__mutated_corpus_reads_as_fast_mvt` |

## The dump

One line per event, in this order:

- `reader !<error>`, and nothing more, when `MvtLazyReader::new` fails, else
  `reader ok <layer count>`;
- for each layer entry, `entry <i> <name> name@<offset>+<length>
  data@<offset>+<length>`, the offsets of the borrowed name and message in
  the input (0 when empty); then `layer !<error>` when decoding it fails,
  else `layer <name> version <v> extent <e> keys <n> values <n> features
  <n>`, a `key <key>` line per key and a `value <value>` line per value;
- for each feature, from `features()`: `feature <k> !<error>`, or `feature
  <k> id <id> type <geom type> value <geom type value> props <has
  properties>` (`-` for none; the type as Rust's `Debug` prints it), then
  `tags <len>: <values>` and `geom <len>: <values>` (the length is the
  iterator's `len()` before it is read), `props <len>`, and a `prop <key>
  <value>` or `prop !<error>` line per property;
- `last ok <id>`, `last !<error>` or `last none` for `feature(count - 1)`
  when the layer has features, and `past <true|false>`: whether
  `feature(count)` is `None`.

An error is `!`, its `MvtError` variant's name, a space and its `Display`
text. A value is `s:<string>`, `f:<f32 bits>`, `d:<f64 bits>` (hex),
`i:<int>`, `u:<uint>`, `si:<sint>`, `b:<bool>` or `null`. Names, keys,
strings and error texts keep printable ASCII but `\` and write every other
byte as `\xNN`. The hash is FNV-1a 64 over each line followed by `\n`.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks, as mln-rs's release builds are.

The files need making again when mln-rs moves to another fast-mvt or buffa
version, or mln-rs's tiles change; the tests' expected case and row
counts change with them.
