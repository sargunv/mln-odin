# mlt_core stream-layer goldens

What mlt-core 0.29.0 (the version mln-rs's `Cargo.lock` pins, built with
`decoding` and `full-encoding`) does with the streams of a tile and with its
codecs. `decoder_stream_decode_test.odin` runs the same inputs through this
package and compares.

| File | What it holds | Test |
| --- | --- | --- |
| `streams.tsv` | Per file of `corpus.tsv` (same order): the path, then the count and FNV-1a 64 hash of the dump of its streams that are not FastPFOR, the same for its FastPFOR streams, and where each stream starts (`<offset>/<kind><hint>`). | `port__decoder__stream__decode__streams_decode_as_mlt_core`, `..._fastpfor_streams_decode_as_mlt_core` |
| `streams_mutations.tsv` | The same per row of `mutations.tsv`: the path, the op and its operands, then the counts, hashes and stream starts of the mutated file. | `port__decoder__stream__decode__mutated_streams_decode_as_mlt_core`, `..._fastpfor_streams_decode_as_mlt_core` |
| `codecs.txt` | Direct calls of the codecs over edge cases and xorshift64-random inputs, one `<op> <args> => <result>` per line: varint parsing (`parse_varint`, `parse_varint_vec`, `parse_varint_vec_all`, 32 and 64 bit), the zigzag, delta, delta2 and component-wise delta decoders and encoders, `encode_rle` and `RleMeta::decode`, byte RLE both ways, `decode_bytes_to_words`, `encode_bools_to_bytes`, Morton (`decode_delta`, `encode_morton`, `from_vertices`, `interleave_bits`, `morton_sort_key`) and integer-encoding's `VarInt`. | `port__codecs__codecs_match_mlt_core` |

## The stream dump

`mlt_core::dump::annotate_tile` finds every stream payload of a tile and the
hint its decoder uses. For each, in file order, two lines:

- `stream <stream offset> <payload offset> <payload length> <hint> <kind>
  <stream type> <logical encoding> <physical encoding> <num_values>`, the
  hint, kind and encodings as their `Debug`;
- the payload as `dump::decode_blob` decodes it, with the decoder's budget
  reset first: `bools <n> <0|1...>`, `ints <n> <values>`, `floats <n>
  <hex of each value's f64 bits>`, `bytes` for a byte payload (not decoded
  here), or `!<error>`.

The kind is the one the stream's header was parsed for (`I`nt, `B`ool,
`F`loat, `V`ertex) and the hint one of `P`resence, `B`ool, `i` (I32), `u`
(U32), `g` (GeometryType), `l` (I64), `L` (U64), `f` (F32), `d` (F64), `s`
(Bytes). The test parses each header at its offset with `parse_stream_meta`
and `take`, as the dump's walker does. An error is its `Display` text, with
printable ASCII but `\` kept and every other byte written `\xNN`. The hash is
FNV-1a 64 over each line followed by `\n`.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks.
