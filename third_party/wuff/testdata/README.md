# wuff goldens

What wuff 0.2.10, built as mln-rs builds it (`brotli` on, `z` off, with the
brotli-decompressor 6.4.2 and bytes 1.12.2 that mln-rs's `Cargo.lock` pins),
returns for each WOFF and WOFF2 input of a corpus. `decompress_woff2_test.odin`
decodes each input with the decoder its line names and compares the result,
the output's length and its SHA-256 with these: the `woff1` cases with
`decompress_woff1_with_custom_z`, the `woff2` cases once with
`decompress_woff2` and once with `decompress_woff2_with_custom_brotli` given
the built-in Brotli decompressor.

| File | What it holds |
| --- | --- |
| `woff.tsv` | One decode per line: the case's name; its input (`crate:<crate dir>:<path>`, a repository file read in place, or `input:<name>` of `inputs.tsv`); a transform of that input (`none`, `truncate:<n>` to its first n bytes, `xor:<index>:<byte>`, `pad:<n>` zero bytes); the decoder (`woff1` or `woff2`); wuff's result (`ok`, or the `WuffErr` variant's Rust name, `GenericError`); and, when ok, the output's length and its SHA-256 (else `-`). |
| `inputs.tsv` | The inputs the oracle built, hex. |

The `woff1` decoder's zlib decompressor (the closure wuff takes) inflates the
table's zlib stream and fails when the stream is invalid, fails its Adler-32
check or does not end within the table's length (flate2 1.1.11, as mln-rs's
`text/woff.rs` `inflate` does, without its up-front ratio check); the test
inflates the whole stream and fails only on an invalid stream, which decides
every case the same way, since wuff rejects any other length.

The repository files are `crates/core/engine`'s `tests/fixtures/khmer.woff`
and `khmer.woff2`, and the render suite's
`testdata/style-spec/assets/font/NotoSerifCJKjp-Regular.woff2` (CFF, 16 MB,
decoding to 24 MB; `mise run deps:style-spec` downloads it): whole, cut,
padded, and with bytes flipped in the header, every byte of the table
directory and every 97th byte of the data. The built inputs are WOFF1 files
of khmer's tables (uncompressed, compressed, mixed, reordered, one table
alone, odd lengths, streams too long, short or invalid, shared or misplaced
data, metadata and private blocks, 0, 300 and 4096 tables) and WOFF2 files
of khmer.woff2's data block re-encoded with brotli 9.1.3 (bytes of the
transformed glyf table's header and streams flipped, glyf/loca with the null
transform, transformed hmtx with each flag combination, collections of one
and two fonts and broken collection directories, implausible sizes). The
`woff2_synth` inputs replace khmer.woff2's glyf with synthetic transformed
glyf tables: every triplet flag, each 255UInt16 code, flag runs past 255
points, coordinate deltas past i16, coordinates reaching i32's bounds and
one past them, composites with each argument form, explicit bounding boxes
and overlap bits, short and long loca, end points of 65535 and 65536, and
streams cut short; add a UIntBase128 with a leading zero byte; and add a
table of zeros sized to compression ratios of 99, 100, 101 and 150.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

Debug and release builds write the same files (no case reaches an arithmetic
overflow). The files need making again when mln-rs moves to another wuff version
or a font of the corpus changes.
