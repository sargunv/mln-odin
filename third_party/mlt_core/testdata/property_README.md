# mlt_core property goldens

What mlt-core 0.26.0, the version mln-rs's `Cargo.lock` pins, reads from a
tile's id and property columns with `Layer::decode_all`, and what its
`ParsedStrings`, `ParsedSharedDict` and `ParsedLayer01::charge_string_copies`
accessors return. `decoder_property_strings_test.odin` decodes the same bytes
through this package's id and property decoders and compares.

| File | What it holds | Test |
| --- | --- | --- |
| `property_cases.txt` | Layers whose string columns mlt-core encodes (`case <name> <bytes in hex>`, then the dump): `writer/<layer>/<config>`, `LayerWriter` layers under the decode goldens' four configurations (README.md) of dictionary-coded, FSST, FSST-dictionary, shared-dictionary and FSST shared-dictionary columns, empty strings and nulls, and one feature; `explicit/<strings>/<ints>`, a layer of plain, optional and sparse string columns and a shared dictionary whose strings `ExplicitEncoder` pins to plain, dictionary, FSST or FSST-dictionary storage and whose integer streams to varint or delta-RLE varint; and `no-offsets/<strings>/<presence>`, a one-column FSST layer with its offset stream cut out, the FSST plain layout mlt-core's v1 writer never writes. | `port__decoder__property__string_layers_decode_as_mlt_core` |
| `property.tsv` | The dumps of every input of the decode goldens: each case of `cases.txt` (`case:<name>`), each file of `corpus.tsv` and each mutation of `mutations.tsv` (the path, the op and its operands, `-` for none), then the dump's line count and FNV-1a 64 hash, then `<layer>=<error>` for each layer `decode_all` fails on. | `port__decoder__property__decode_goldens_decode_as_mlt_core` |
| `strings.txt` | 400 `ParsedStrings::new` columns, chosen by xorshift64 from a fixed seed: ends on and off the corpus's character boundaries, past it and before the previous end, null boundaries and the extremes of `i32`, and every fifth the previous column over a longer corpus or under another name. Each is `strings <name> <ends, comma-separated> <corpus in hex>` (`-` for none), then `count`, the accessors' lines below and `eq <0/1>`, whether the column equals the one before. | `port__decoder__property__parsed_strings_accessors_match_mlt_core` |

## The dump

One line per event:

- `parse !<error>` when `Parser::parse_layers` fails, else `parse ok <layer
  count>`, then per layer `layer <i> tag01 <name>` (or `unknown`), then
  `decode !<error>`, or for a decoded tag `0x01` layer:
  - `names <n>: <names>` (`iterate_prop_names`), then `id -`, or `id <feature
    count> <dense count>` and `ids <n>: <id|->...`;
  - per column `k`: a scalar column is `prop <k> <kind> <feature count>
    <dense count>` and `values <n>: <value|->...` (floats as the hex of their
    bits); a string column is `prop <k> str <feature count>`, then
    `presence` (`presence_bools`), `dict <n> <entries>` and `codes` or `dict -`
    (`dictionary`), `get` for every feature and one past the last, `dense`
    (`dense_values`) and `materialize`; a shared dictionary is `prop <k>
    shared_dict <corpus length> <corpus>` and per item `item <feature count>
    <n>: <start..end|->...`, the byte span in the corpus of `get` for every
    feature and one past the last;
  - `charge <bytes>`, what `charge_string_copies` charges a fresh `Decoder`,
    and `charge-1`, what it does to one whose limit is a byte less.

Every layer of a tile decodes with one `Decoder`. Rust's `decode_all`
decodes the id, then the geometry, then the properties; a `decode !` line
from the geometry is the one the Odin test can't reproduce, since it
decodes no geometry, so it takes the error from the golden when its own id
and properties decode, or fail on a property, and counts those layers.

An error is its `Display` text. Names, strings and error texts keep
printable ASCII but `\` and write every other byte as `\xNN`. The hash is
FNV-1a 64 over each line followed by `\n`.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks, as mln-rs's release builds are.

The files need making again when mln-rs moves to another mlt-core version or the
decode goldens change; the tests' expected case and row counts change with them.
