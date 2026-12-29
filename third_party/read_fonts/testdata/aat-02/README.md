# aat-02 goldens

These files record what read-fonts 0.46.0 reads from the `morx` (extended
glyph metamorphosis) and `mort` (glyph metamorphosis) tables. The build
matches `../README.md`: default features, with overflow checks off. The
golden tests in `../../tables_morx_test.odin` build the same text through
this package and compare it exactly, using `golden_expect`.

read-fonts 0.47.0, whose legacy states are signed, wrote the `mort` state table
cases of `synth-cases.morx.txt`.

| File | What it holds | Test |
| --- | --- | --- |
| `standin-morx-*.ttf` | Stand-ins for the `font-test-data` fonts read-fonts' morx tests read (`morx::ONE`, `FOUR`, `EIGHTEEN`, `THIRTY_FOUR` and `FORTY_ONE`; that crate is not on crates.io). Each is a font of one `morx` chain (default flags 1, one feature `(4, 0, 1, 0xFFFFFFFF)`) holding one subtable of the kind its test reads: noncontextual, rearrangement, contextual, insertion and ligature, carrying what those tests assert on, plus a `maxp` of 12 glyphs. The oracle runs the tests' assertions against them through the real crate before it writes anything else. | `port__tables__morx__tests__*` |
| `<font>.morx.txt` | For each font of each corpus file, of five macOS fonts with `morx` tables (Geeza Pro, Hoefler Text, Kailasa, Skia and Myanmar MN, used only when their SHA-256 matches) and of the stand-ins: the font's `maxp` glyph count, then its `morx` and `mort` tables (a table shared with an earlier member is named once). Each table: whether `TableProvider`'s read is the same as a direct read, the header and byte ranges, then per chain its fields, byte ranges and features, and per subtable its fields, coverage flags and data length; the subtable's kind (`kind()` and `read_with_args` agree), dumped by kind: a state table's classes for the glyphs `0..num_glyphs + 2` and 0xFFFF (as runs of equal results), its entries (new state, flags and the payload read through the table's payload type) for states 0 to 8 and the first 32 classes; a contextual `morx` subtable's lookups up to one past the largest lookup index its entries name; a contextual `mort` subtable's substitutions for each distinct non-zero word offset its entries name, and at the edges of the offset range; a ligature subtable's arrays (lengths and first 32 items) or, for `mort`, its `ligature_action`, `component` and `ligature` reads around the header's offsets and the data's end; a noncontextual lookup; an insertion subtable's glyphs. Then the kind's `parts`, and whether `from_parts` rebuilds the same kind. Errors are read-fonts' Display text. | `port__tables__morx__corpus_matches_read_fonts`, `port__tables__morx__aat_fonts_match_read_fonts`, `port__tables__morx__standins_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.morx.txt` for each macOS font (`../README.md`). | `port__tables__morx__corpus_matches_read_fonts`, `port__tables__morx__aat_fonts_match_read_fonts`, `port__tables__morx__standins_match_read_fonts` |
| `synth-cases.bin` | Synthesized cases: each record is `name_len: u8, name, kind_len: u8, kind, data_len: u32 (big-endian), data`. Kinds: `morx` and `mort` (a whole table: every subtable kind and reserved and unknown formats, truncated at many points, zero and oversized chain and subtable lengths, chain, feature and subtable counts past the data), `morx-kind` and `mort-kind` (a coverage word, `u32` or `u16`, then subtable data: each kind's data read as every format, cut short, and with offsets past or at the end, odd tails, bad state table offsets, zero classes and raw legacy new states) and `default` (the `Default` of every table type). | `port__tables__morx__synth_cases_match_read_fonts` |
| `synth-cases.morx.txt` | Each case of `synth-cases.bin` dumped as above, over the glyphs `0..24` and 0xFFFF. | `port__tables__morx__synth_cases_match_read_fonts` |

A system font that is missing, or whose hash differs, is skipped by the test.

## Oracle

It reads the corpus fonts, including `testdata/fonts/synth-*`, which the `lib`
binary writes, and writes every file here.

The files need making again when mln-rs moves to another read-fonts version, or
when a font joins the corpus.
