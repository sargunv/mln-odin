# brotli_decompressor goldens

What brotli-decompressor 6.3.1, the version mln-rs's `Cargo.lock` pins,
returns for one `BrotliDecompressStream` call over a whole input into an
output buffer of a given size, from a fresh decoder, driven as wuff 0.2.10's
`brotli/rust.rs` drives it (its `HeapAlloc` allocator included). The tests
in `decode_test.odin` decode each case with the package's decoder, and with
macOS's there, and compare the result, `total_out` and the output with these.

| File | What it holds |
| --- | --- |
| `cases.tsv` | One decode per line: the case's name; its input (`hex:<bytes>`, `stream:<name>` of `streams.tsv`, or `crate:<crate dir>:<path>:<offset>:<length>`, bytes of a repository file read in place); a transform of that input (`none`, `truncate:<n>`, `xor:<index>:<byte>`, `pad:<n>` zero bytes); the output buffer's size; brotli-decompressor's result (its Rust name); the output offset after the call; and the FNV-1a 64 hash of the output written. |
| `streams.tsv` | The inputs that brotli 9.1.3's encoder made, hex: text, incompressible bytes, a run of zeros, mixed data and nothing, at qualities 0, 1, 5, 9 and 11 and windows of 2^10 to 2^24 bytes; and `period_q9_w10`, 1,000 random bytes five times, whose copies reach almost the whole window back. |

Each input is decoded at its decoded size, one byte more and one byte less,
half of it and none; cut to nothing, one byte, half and all but one byte;
with one byte corrupted near the start, at a third and at the middle; and
followed by three zero bytes (WOFF2's padding). A sweep (`sweep_*` cases)
damages each input further: evenly spaced bytes (96 per stream of the khmer
font, 12 of the CJK font, 64 of the vectors and 16 of each encoder stream)
each flipped with the masks 0x01, 0x80, 0xff and 0x3c at the decoded size,
and with 0x01 at half of it; and the input cut at each of those offsets.

`period_q9_w10` has only a few of these cases.

The package's decoder gives brotli-decompressor's result, `total_out` and output
in every case. macOS's gives the same but for one kind of result: when a damaged
stream's output buffer fills just as its input runs out, brotli-decompressor can
say `NeedsMoreInput` where macOS's decoder says `NeedsMoreOutput`. The test
accepts that, and only that, difference, from macOS's decoder; wuff takes
neither as success.

The inputs are the Brotli streams of mln-rs's WOFF2 fonts
(`crates/core/engine`'s `tests/fixtures/khmer.woff2`, and the render suite's
`testdata/style-spec/assets/font/NotoSerifCJKjp-Regular.woff2`, which
`mise run deps:style-spec` downloads), the vectors of brotli-decompressor's
own one-call tests, and the encoder streams.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another brotli-decompressor
version or a WOFF2 font of the corpus changes (the font test then fails on it).
