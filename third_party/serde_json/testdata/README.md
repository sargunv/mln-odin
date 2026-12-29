# serde_json goldens

What serde_json 1.0.157 (features `preserve_order`, `float_roundtrip`) and
serde_json_borrow 0.9.0 do with each input, at the versions mln-rs's
`Cargo.lock` pins (serde 1.0.230, zmij 1.0.23, indexmap 2.15.0). The tests
beside this directory compare this package against them.

| File | What it holds | Test |
| --- | --- | --- |
| `cases.tsv` | Generated edge cases: literals, structure, duplicate keys, numbers (u64/i64/f64 limits, `-0`, overflow, long digit strings, huge exponents), escapes, surrogates, UTF-8, depth 126–10000, positions on later lines. Per case, hex-encoded: the input; serde_json's `Value` as compact and pretty JSON, or the error's category and text; serde_json_borrow's tree as compact JSON, or the error's text. | `port__de__cases_read_as_serde_json` |
| `corpus.tsv` | Every `*.json` and `*.geojson` file `git ls-files` lists in mln-rs (read in place by the test): serde_json's verdict, and the length and FNV-1a 64 hash of its compact and pretty output and of serde_json_borrow's compact output. | `port__de__repository_corpus_reads_as_serde_json` |
| `random.tsv` | Per chunk of 10,000 pseudo-random items, the FNV-1a 64 hash of their outcome lines: `f64_write` (200,000 f64s through `to_string`), `f32_write` (100,000 f32s), `number_parse` (200,000 number texts, some malformed). The tests regenerate the items with the same xorshift64 generators. | `port__ser__random_floats_write_as_serde_json`, `port__de__random_numbers_read_as_serde_json` |
| `writes.tsv` | f64 and f32 values (non-finite ones too) through `to_string` and through `json!`. | `port__ser__floats_write_as_serde_json` |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when a JSON file of mln-rs changes (the
corpus test then fails on it) or when mln-rs moves to another serde_json
version. The generators in the tests (`random_number`, `random_f64`,
`random_f32`) must stay exact ports of the oracle's.
