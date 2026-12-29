# aat-01 goldens

These files record what read-fonts 0.46.0 reads from the AAT lookup tables
(formats 0, 2, 4, 6, 8 and 10), legacy and extended state tables, and the
`ankr`, `trak`, `feat` and `ltag` tables. The build matches `../README.md`:
default features, with overflow checks off. The golden tests in
`../../tables_aat_test.odin` build the same text through this package and
compare it exactly, using `golden_expect`.

read-fonts 0.47.0, whose states are signed, wrote the state table cases of
`synth-cases.aat.txt`.

| File | What it holds | Test |
| --- | --- | --- |
| `<font>.aat.txt` | For each font of each corpus file, and of five macOS fonts with AAT tables (Geeza Pro, Hoefler Text, Kailasa, Skia and Myanmar MN, used only when their SHA-256 matches): the font's `maxp` glyph count, then its `ankr`, `trak`, `feat`, `ltag` and `morx` tables (a table shared with an earlier member is named once). `ankr`, `trak`, `feat` and `ltag` are dumped field by field, with every anchor point list, track, per-size value list, feature name, setting and language tag. The `morx` header is walked by hand (the `morx` table belongs to another unit) to reach each subtable's extended state table (its class lookup, class probes and every entry of up to 128 states) or lookup (format 4 subtables, and the substitution lookups of contextual subtables). Every lookup lists its fields and its value for each glyph from 0 to 0xFFFF, as runs of equal results. Errors are read-fonts' Display text. | `port__tables__aat__corpus_matches_read_fonts`, `port__tables__aat__aat_fonts_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.aat.txt` for each macOS font (`../README.md`). | `port__tables__aat__corpus_matches_read_fonts`, `port__tables__aat__aat_fonts_match_read_fonts` |
| `synth-cases.bin` | Synthesized tables: read-fonts' own test buffers and edge cases (odd and truncated data, unsorted and duplicate entries, bad unit sizes and offsets, zero classes, negative legacy states, invalid UTF-8 tags). Each record is `name_len: u8, name, kind_len: u8, kind, data_len: u32 (big-endian), data`. | `port__tables__aat__synth_cases_match_read_fonts` |
| `synth-cases.aat.txt` | Each case of `synth-cases.bin` read as its kind (a lookup of `u16`, `u32` or glyph ids; an extended state table, legacy state table or state entry with a 0-, 2- or 4-byte payload; or an `ankr`, `trak`, `feat` or `ltag` table) and dumped as above. | `port__tables__aat__synth_cases_match_read_fonts` |

A system font that is missing, or whose hash differs, is skipped by the test.

## Oracle

It reads the corpus fonts, including `testdata/fonts/synth-*`, which the `lib`
binary writes, and also writes `synth-cases.bin`.
