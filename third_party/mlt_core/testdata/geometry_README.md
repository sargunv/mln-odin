# mlt_core geometry goldens

What mlt-core 0.26.0 (the version mln-rs's `Cargo.lock` pins, built with
`decoding` and `full-encoding`) decodes from a v1 geometry column. The
`port__decoder__geometry__*` tests in `decoder_model01_test.odin` read the
same columns through this package's `raw_geometry_from_bytes` and
`raw_geometry_decode` and compare.

mlt-core keeps `RawGeometry` private, so the oracle reads each column through
the public API: inside a one-layer tile whose v1 layer `g` (extent 4096) holds
only that column, read with `Parser::parse_layers` and decoded with
`Layer::decode_all`. The layer reads the column with the same stream parsing as
`RawGeometry::from_bytes`, but rejects a zero stream count and a column shorter
than its stream count before that; columns it would reject so stay out of the
corpus. When the column's streams end before its bytes do, the layer fails with
`found <n> bytes after the expected end of layer`, which the tests report the
same way from `from_bytes`'s unread bytes.

| File | What it holds | Test |
| --- | --- | --- |
| `geometry_cases.txt` | First a `type <u8> <Display> mesh <0\|1> polygon <0\|1> linestring <0\|1> multi <0\|1>` line per `GeometryType`. Then hand-written columns, each a `case <name> <budget\|-> <column in hex>` line followed by its dump: every geometry type and invalid type values, each topology shape (geometry, part and ring lengths in every combination, with and without lines), lengths that run short or overflow, duplicate and unexpected streams, vertex and Morton dictionaries and their bad indices, pre-tessellated polygons with every rebasing error, triangle lengths without an index buffer, bytes that do not parse, and decoder budgets (`-` is the default 64 MiB) that stop the decode at each allocation. | `port__decoder__geometry__geometry_types_match_mlt_core`, `port__decoder__geometry__cases_decode_as_mlt_core` |
| `geometry_corpus.tsv` | Every geometry column of every file of `corpus.tsv`, as `mlt_core::dump::annotate_tile` finds it (a `column[<i>] Geometry` region): the file's path, the column's offset and length, then the line count and FNV-1a 64 hash of its dump. | `port__decoder__geometry__corpus_decodes_as_mlt_core`, `port__decoder__geometry__rebasing_to_features_gives_the_stored_indices` |
| `geometry_mutations.tsv` | Eight mutations of each corpus column, chosen by xorshift64 seeded from the path's hash: five bytes set within the first five bytes of a stream (its type, encoding and counts), two bytes set anywhere, and one cut (`set <i> <v>`: byte i of the column becomes v; `cut <n> 0`: its first n bytes); the path, the column's offset and length, the op and its operands, then the line count and hash of the mutated column's dump. Mutations the layer would reject before its streams (see above) are left out. | `port__decoder__geometry__mutated_corpus_decodes_as_mlt_core` |

## The dump

One line per event:

- `parse !<error>`, and nothing more, when the column does not parse, else
  `parse ok`;
- `decode !<error>` when the decode fails, else `types <n>: <u8>...`, then
  `geometry_offsets`, `part_offsets`, `ring_offsets`, `index_buffer`,
  `triangle_offsets` and `vertices`, each `<name> -` or `<name> <n>:
  <values>`, then `layout <Debug>`, `stride <s> features <n>`, and for each
  feature index `i` from 0 to the feature count (one past the last)
  `vertex <i> <start> <end> <count>` from `vertex_range` and `vertex_count`,
  or `vertex <i> !<error>`;
- `consumed <decoder.consumed()>`.

An error is its `Display` text, with printable ASCII but `\` kept and every
other byte written `\xNN`. The hash is FNV-1a 64 over each line followed by
`\n`.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks.

The files need making again when mln-rs moves to another mlt-core version or the
corpus changes; the tests' expected case and row counts change with them.
