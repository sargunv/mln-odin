# read_fonts goldens: cff-01 (CFF and CFF2 containers)

What read-fonts 0.46.0's `ps::cff` module (`index.rs`, `dict.rs`,
`blend.rs`, `stack.rs`, `charset.rs`, and the generated `v1` and `v2`
tables) reads, built with overflow checks off as in mln-rs's release builds.

Every file is a list of lines; results are indented by two spaces under the
line they belong to. The golden tests in `../../ps_cff_dict_test.odin` compute
the same text through the Odin code and compare the whole of it with
`golden_expect` (`../../golden.odin`). Fixed values are written as their bits
in hex, errors as `model::Error`'s `Debug` name or `ReadError`'s `Display`
text, and `usize` values as Rust prints them (the Odin code's `int` read as
unsigned).

| File | Inputs | Results | Test |
| --- | --- | --- | --- |
| `<font>.cff.txt`, listed in `fonts.txt` | each corpus font (`../README.md`) with a `CFF ` or `CFF2` table, per collection member | a walk of the table: the header; every INDEX as the generated reader and as `index::Index` read it (offsets and objects, at most 512); the tokens and entries of the Top DICT, the Private DICTs (CFF2's also blended at nine coordinate sets) and the Font DICTs; the charset (CFF only); local subroutines; FDSelect; and the CFF2 variation store's scalars | `port__ps__cff__font_tables_match_read_fonts`, which also checks that the corpus fonts not listed have no such table |
| `system-fonts.sha256` | the font itself | The SHA-256 of `<font>.cff.txt` for each macOS font (`../README.md`). | `port__ps__cff__font_tables_match_read_fonts`, which also checks that the corpus fonts not listed have no such table |
| `noto-serif-display-trimmed.ttf.cff.txt` | `noto-serif-display-trimmed.ttf`, font-test-data's `NOTO_SERIF_DISPLAY_TRIMMED` (font-test-data is not published; the file is copied from the fontations repository) | the same walk | `port__ps__cff__noto_serif_display_matches_read_fonts` |
| `cases.txt` | synthesized, by hand and seeded: `dict <hex>` (every operator with operands, real numbers, BlueScale, FontMatrix, delta arrays, overflowing ranges, truncations, the stack limit); `blend <store index> <coords> <hex>` and `scalars <store index> <coords>` over the store of font-test-data's `cff2::EXAMPLE`; `index <1\|2> <hex>`; `charset <offset> <glyph count> <hex>`; `fdselect <hex>`; `header1 <hex>` and `table2 <hex>` (whole `CFF ` and `CFF2` tables and their cuts) | tokens and entries; blended entries; scalars; the INDEX dump; the charset's string ids, glyph ids and iteration; the FDSelect; the walk | `port__ps__cff__cases_match_read_fonts` |

A results line that a walk writes is not indented (`dict case-cff0-top ...`);
its label begins with `case`, which no input line's second field does.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

`LastResort.otf`, the corpus's one system font with a CFF table, is read only
when its SHA-256 matches `../README.md`'s; without it, its `.cff.txt` and its
line in `fonts.txt` are not written, and the test skips it. The files need
making again when mln-rs moves to another read-fonts version, or when a font
joins the corpus.
