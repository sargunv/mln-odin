# kern-01 goldens

These files record what read-fonts 0.46.0 reads from the `kern` tables (the
OpenType and Apple layouts, subtable formats 0, 1, 2 and 3) and the `kerx`
table (subtable formats 0, 1, 2, 4 and 6). The build matches `../README.md`:
default features, with overflow checks off. The golden tests in
`../../tables_kern_test.odin` build the same text through this package and
compare it exactly, using `golden_expect`.

read-fonts 0.47.0, which takes the class values of a `kerx` format 2 subtable as
byte offsets, wrote the cases of `synth-cases.kern.txt` with such a subtable and
the digests of the two macOS fonts that have one.

| File | What it holds | Test |
| --- | --- | --- |
| `<font>.kern.txt` | For each font of each corpus file, and of eight macOS fonts with `kern` or `kerx` tables (Arial Narrow, Geeza Pro, Apple Chancery, Skia, Hoefler Text, Arial Hebrew, Malayalam MN and Kannada MN, used only when their SHA-256 matches): the font's `kern` and `kerx` tables. Each table lists its header and every subtable's header, coverage flags and kind. Format 0 subtables list their pairs, grouped by left glyph, with the `kerning` result where it differs from the pair's value. State-table subtables (formats 1 and 4) list the entries of their first states, and extended state tables also list their class lookup's values for a set of probe glyphs. Format 4 subtables list their action kind and first values. Every subtable with a `kerning` method is kerned for each pair of glyphs from 0 to 511, plus 0xFFFF, 0x10000 and `u32::MAX`: the dump lists the non-zero results, then counts the non-zero, zero and missing results. Errors are read-fonts' Display text. | `port__tables__kern__corpus_matches_read_fonts`, `port__tables__kern__kern_fonts_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.kern.txt` for each macOS font (`../README.md`). | `port__tables__kern__corpus_matches_read_fonts`, `port__tables__kern__kern_fonts_match_read_fonts` |
| `synth-cases.bin` | Synthesized tables: read-fonts' own test tables and edge cases. These cover truncated headers and subtables, bad and oversized length fields, unknown formats and versions, unsorted and duplicate pairs, out-of-range class offsets and indices, format 4 action types, and format 6 short and long values with and without a kerning vector. Each record is `name_len: u8, name, kind_len: u8, kind, data_len: u32 (big-endian), data`, where the kind is `kern` or `kerx`. | `port__tables__kern__synth_cases_match_read_fonts` |
| `synth-cases.kern.txt` | Each case of `synth-cases.bin` read as its kind and dumped as above. | `port__tables__kern__synth_cases_match_read_fonts` |

The test skips any system font that is missing or whose hash differs. No
system font in the set has a `kerx` format 6 subtable, so only the synthesized
cases cover that format.

## Oracle

It reads the corpus fonts, including `testdata/fonts/synth-*`, which the `lib`
binary writes, and it also writes `synth-cases.bin`.
