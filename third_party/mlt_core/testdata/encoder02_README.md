# mlt_core stream encoder goldens

`encoder02.txt` holds what mlt-core 0.29.0, the version mln-rs's `Cargo.lock`
pins, writes for inputs of its integer and string encoders: the
`Encoder`'s framing, the stream writers and their optimizer, string
deduplication and FSST compression. Each line is `<op> <args> => <result>`:

| Lines | What they hold | Test |
| --- | --- | --- |
| `int <type> <config> <values> => <bytes>` | `Codecs::write_int_stream` of `u8`, `i8`, `u32`, `i32`, `u64` and `i64` values under four configs (below): edge values, generated data from 2 to 70,000 values, and every integer stream of the three real tiles below, decoded | `port__encoder__stream__streams_match_mlt_core` |
| `bool present\|data <bits> => <bytes>` | `Codecs::write_bool_stream` as a presence or a data stream, and every bool stream of the real tiles | the same |
| `float f32\|f64 <bits> => <bytes>` | `Codecs::write_float_stream`, values as the hex of their bits (NaN, infinities, subnormals) | the same |
| `dedup <strings> => <unique> <indices>` | `dedup_strings` | the same |
| `profile u32\|u64 <values> => <profile>` | `DataProfile::profile` over the whole slice: `avg_run_length` and `delta_avg_run_length` as the hex of their bits, `is_sorted`, `total_bits`, `delta_total_bits`, then `delta_is_beneficial`, `rle_is_viable` and `delta_rle_is_viable` (`0`/`1`) | `port__encoder__stream__optimizer__profiles_match_mlt_core` |
| `sample <len> => <start> <count>` | where `DataProfile::take_sample` starts in `len` values and how many it takes | the same |
| `frame <form> <name> <extent> <count> <meta> <data> => <bytes>` | column metadata (`T:<type>` is `write_column_type`, `H:<type>:<name>` is `write_column_header`), data bytes (`data:<n>` is `n` bytes `i * 7`), then `write_header01` and `into_layer_bytes` (`layer`) or `into_raw_bytes` (`raw`); `frame raw-data-only` is data without a header | `port__encoder__writer__frames_match_mlt_core` |
| `fsst <strings> => <blob>` | `compress_fsst`: symbol lengths, symbol bytes, corpus and value lengths | `port__codecs__fsst__compression_matches_mlt_core` |
| `fsst_with <train> <strings> => <blob>` | `compress_fsst_with`, the compressor trained on `<train>` | the same |

A config is `native` (`Profile::Native(Network::Cellular4G)`), `nofastpfor`
(the same `with_fastpfor(false)`), `web` (`Profile::Web(Network::Cellular4G)`)
or `explicit:<logical>:<physical>` (an `Encoder::explicit` whose
`ExplicitEncoder::all` pins every stream to that `IntEncoder`; the big
generated inputs run under `native` and `nofastpfor` only).

Values are decimal and comma-separated, `.` for none, and each is converted
to the stream's type with Rust's `as`; or one of these generators, over
xorshift64 (`x ^= x << 13; x ^= x >> 7; x ^= x << 17`) seeded with `seed`:

- `rand:<seed>:<n>:<bits>`: the low `bits` of each draw;
- `srand:<seed>:<n>:<bits>`: the same, less `2^(bits-1)`;
- `seq:<start>:<step>:<n>`: `start + i*step`, wrapping;
- `runs:<seed>:<n>:<bits>:<maxrun>`: a value (the low `bits` of a draw)
  repeated `1 + draw % maxrun` times, until `n` values.

Bits are a string of `0`/`1` (`.` for none), `brand:<seed>:<n>` (the low bit
of each draw) or `bruns:<seed>:<n>:<maxrun>` (runs of the draw's low bit, as
`runs`). A string list is `.` for none, else comma-separated hex of each
string's UTF-8 bytes, `~` for an empty one. Bytes are `~` when empty,
lowercase hex up to 512 bytes, else `#<len>:<FNV-1a 64 as 16 hex digits>`.
An error is `!` and its `Display` text.

The real tiles are the render tests' `counties-7-37-48.mlt`,
`mlt/14/8717/5679.mlt` and `14-4357-6245.mlt` (under
`tools/render-test/testdata/style-spec/assets/tiles/`): their integer and bool
streams as `mlt_core::dump` decodes them, and the first 400 values of each
string column.

## Oracle

The oracle, the Rust program that wrote these files, is built without debug
assertions or overflow checks, as mln-rs's release builds are.

The files need making again when mln-rs moves to another mlt-core version; the
tests' line counts change with the corpus.
