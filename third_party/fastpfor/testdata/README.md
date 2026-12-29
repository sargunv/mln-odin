# fastpfor goldens

What fastpfor 0.10.1, the version mln-rs's `Cargo.lock` pins, encodes and
decodes with `FastPForSequential32x256`, the only codec mln-rs reaches
(mlt-core 0.26.0 decodes FastPFOR streams with it in `codecs/fastpfor.rs`, and
its encoder writes them with it). The crate is built as mlt-core builds it:
features `rust` and the default `simd`, so on aarch64 its `Auto` kernels run
the NEON sequential code, which this package's portable kernels must match.

| Rows of `codec.tsv` | What they hold | Test |
| --- | --- | --- |
| `pack`, `unpack` | The crate's 32-value kernels (`bit_pack32::fast_pack`, `bit_unpack32::fast_unpack`) at every width 0 to 32: two packs per width (values masked to the width, and full 32-bit values the kernel must mask), one unpack of random words. | `port__bit_pack32__*`, `port__bit_unpack32__every_width_matches_rust` (the kernels' units) |
| `mlt` | The 15 word streams mlt-core hands the codec when mln-rs decodes mln-rs's MLT tiles (`crates/core/engine/testdata/test/fixtures/map/issue12432/0-0-0-fastpfor.mlt`; `0-0-0.mlt` has none), with the expected length mlt-core passes, and the decode's result. | `port__fastpfor__codec_matches_rust` |
| `case` | Encodings of generated inputs: lengths around the 256-value block, the 128-value group and the 65,536-value page (up to two pages and more); every bit width 0 to 32, with and without a tail; exceptions of every width above eight base widths, dense exceptions over a page, all-exception blocks, the single-extra-bit (index 1) exception path; constant, ascending, descending, alternating, spike, xorshift64 data; and the decoded values of every `mlt` row, re-encoded. Each decodes back to its input with and without the expected length. | `port__fastpfor__codec_matches_rust` |
| `decode` | Decodes of bad and changed streams: empty input, fuzzer regressions, 400 random streams with a plausible header, exception arrays whose count is the page size (accepted) or one more (rejected), hand-assembled pages with a bit width or exception width of 32 (accepted) and 33 (rejected) and with a block that runs into the page's metadata (rejected), and, for seven base cases, every expected length that matters, every truncation, padding, every single-bit flip and four word overwrites at every index; each with its result (`ok`, the count and hash of the values, or the error's `Display` text). | `port__fastpfor__codec_matches_rust` |

The header of `codec.tsv` defines every row and the input generators
(xorshift64 with the parameters it names), which the tests reimplement, so
large inputs are not stored; encodings past 600 words are stored as their
word count and FNV-1a 64 hash. The crate panics on none of the rows.

## Oracle

Two Rust programs that are not in this tree made the files, built without debug
assertions or overflow checks, as mln-rs's release builds are:

- One decodes the MLT tiles with mlt-core 0.26.0 against a copy of fastpfor
  0.10.1 whose `FastPForCodec::decode` also records the words and expected
  length it is given. Its records are the inputs of the codec's cases.
- The other runs the unmodified crate and its kernel sources over the corpus
  and writes `codec.tsv`.

The files need making again when mln-rs moves to another fastpfor or mlt-core
version, or mln-rs's MLT tiles change.
