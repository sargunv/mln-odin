# fsst goldens

What fsst-rs 0.7.0 — the patched copy in `patches/fsst-rs` that mln-rs's
`Cargo.toml` points at — trains and compresses through the API mlt-core
0.26.0's encoder reaches: `Compressor::train`, `Compressor::compress`,
`Compressor::symbol_table` and `Compressor::symbol_lengths` (mlt-core's
`codecs/fsst.rs`, `encoder/property/strings.rs` and
`encoder/property/shared_dict.rs`), plus `Compressor::compress_into` with a
buffer of exactly the compressed size, which reaches its one-byte tail.
`lib_test.odin` (`port__lib__training_and_compression_match_fsst`) trains this
package's `Compressor` on each case's values and compares the symbol table,
the lengths and every compression byte for byte.

## cases.tsv

Lines starting with `#` are comments; fields are separated by tabs; bytes
are lowercase hex (an empty field is no bytes). Each case is a run of rows:

- `case`, its name;
- `value`, one training value (in order; `Compressor::train` gets them all);
- `order` (MVT cases), the column as it stands, as comma-separated indices
  into the values;
- `symbols`, `symbol_table()` as comma-separated 16-digit hex `u64`s
  (`Symbol::to_u64`);
- `symbol_lens`, `Symbol::len` of each of them, comma-separated;
- `lengths`, `symbol_lengths()`;
- `compress`, an input and what `compress` returns for it;
- `compress_into`, an input, the buffer's length (the length of `compress`'s
  result) and what `compress_into` writes into it;
- `end`.

An input is `unique` (the values concatenated), `plain` (the values in
`order`, concatenated, as mlt-core compresses a column), `value:<i>` (the
value alone; the first 256, as mlt-core's viability probe compresses them) or
`hex:<bytes>`. An output longer than 512 bytes is written
`fnv1a64:<length>:<FNV-1a 64 hash in hex>`.

| Cases | What they hold |
| --- | --- |
| `crate/*` | The corpora of the crate's own tests `test_builder` and `test_no_duplicate_symbols`. |
| `edge/*` | No values, empty values, values of 1 to 24 bytes, zero and 0xff bytes (the escape code's value), every byte value, long runs, and corpora of at least 16 KiB, which training samples, among them one whose empty values make the sampler wrap around, one of exactly 16 KiB, and lines whose lengths are whole multiples of the sampler's 512-byte chunk. |
| `random/*` | Pseudo-random (xorshift64) values over alphabets of 2, 4, 16 and 256 letters, one to 250 values of up to 160 bytes. |
| `text/utf8` | Place names in many scripts, repeated. |
| `mvt/<tile>/<layer>/<key>` | Every string column of twelve MVT tiles of mln-rs's tests (the engine's `issue12432` and `invalid_utf8` fixtures, the render tests' Mapbox Streets v7 and city tiles, and mln-rs's large-bucket tile): the column's distinct values in first-seen order, which mlt-core's encoder trains on, and the column itself. |

Every case also compresses a few extra inputs: the empty string, one byte
(`a`, 0x00, 0xff), `xyz123`, `Street`, a short phrase and (non-MVT cases) all
256 byte values.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
builds without debug assertions or overflow checks, as mln-rs's release builds
do.

The files need making again when mln-rs moves to another fsst-rs version or
changes its patch, or the MVT tiles change.
