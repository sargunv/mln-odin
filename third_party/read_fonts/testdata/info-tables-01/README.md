# info-tables-01 goldens

What read-fonts 0.46.0 reads from the OS/2, name, post, hdmx, gasp and VORG
tables, compared exactly by the tests in
`../../tables_name_test.odin`. The corpus and the dump helpers are those of
`../README.md`.

| File | What it holds | Test |
| --- | --- | --- |
| `<font>.info.txt` | For each face of each corpus file: maxp's glyph count (hdmx and VORG are read with it), then for each of the six tables either `missing` or every accessor, byte range and `MinByteRange` of the table, each name record and language tag with its decoded string (character count and the Debug text, non-printable characters as `\u{..}`), each hdmx record, `record_for_size` for every size, the order of neighbouring records, each VORG metric and `vertical_origin_y` around them; then one summary line per copy of the table truncated at each length up to 110 bytes and at its last byte. Errors are read-fonts' Display text. | `port__tables__info_tables_match_read_fonts` |
| `system-fonts.sha256` | The SHA-256 of `<font>.info.txt` for each macOS font (`../README.md`). | `port__tables__info_tables_match_read_fonts` |
| `tables/<name>.bin` | Synthesized tables: OS/2 versions 0 to 6 (short, long, unknown selection bits), name tables covering every string-decoding edge (unpaired and lone surrogates, odd lengths, Mac Roman, unknown encodings, out-of-bounds strings, language tags, a storage offset past the end, missing records), post versions 1, 2, 2.5 and 3, hdmx with sorted, unsorted, zero-size, short and truncated records, gasp with unknown flag bits and missing ranges, VORG with duplicate and unsorted entries. | (read by the next test) |
| `tables.info.txt` | The dump above of each synthesized table. | `port__tables__synthesized_tables_match_read_fonts` |
| `mac-roman.txt` | `Encoding::new` for platforms 0 to 4 and encodings 0 to 11; `MacRomanMapping::decode` of every byte and the encoding back; `encode` of every scalar value that maps to a byte of 0x80 or more, and the count that maps to none. | `port__tables__name__mac_roman_matches_read_fonts` |

## Oracle

The system fonts of the corpus are dumped only when their SHA-256 matches the
recorded one; a test skips a font that is missing or differs.
