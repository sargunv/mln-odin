# read_fonts goldens: cff-02 (the CFF font model)

What read-fonts 0.46.0 makes of CFF and CFF2 fonts through `ps::cff::font`
(`CffFontRef`, `Subfont`, `Metadata`), the `CFF ` and `CFF2` tables
(`ps::cff::v1::Cff`, `ps::cff::v2::Cff2`) and FDSelect lookup
(`ps::cff::fd_select`), built with overflow checks off as in mln-rs's
release builds.

Every file is a list of lines; results are indented under the line they
belong to. The golden tests in `../../ps_cff_font_test.odin` compute the same
text through the Odin code and compare the whole of it with `golden_expect`
(`../../golden.odin`). Fixed values are written as their bits in hex, `f32`
values as `0x` and their bits, byte strings as `=` and their hex (`-` for
none), errors as `model::Error`'s `Debug` name or `ReadError`'s `Display`
text.

| File | Inputs | Results | Test |
| --- | --- | --- | --- |
| `<font>.cff-font.txt`, listed in `fonts.txt` | each corpus font (`../README.md`) with a `CFF ` or `CFF2` table, per collection member | the table as `Cff`/`Cff2` reads it (header, INDEX counts, names, strings, charsets); the font's constructors, properties, strings, charset and metadata; every subfont (at most 64) at five coordinate sets, its transforms and hinting parameters; and every glyph (at most 2048) at each set: width, evaluated width, advances, extents and its drawing | `port__ps__cff__font__corpus_fonts_match_read_fonts`, which also checks that the corpus fonts not listed have no such table |
| `system-fonts.sha256` | the font itself | The SHA-256 of `<font>.cff-font.txt` for each macOS font (`../README.md`). | `port__ps__cff__font__corpus_fonts_match_read_fonts`, which also checks that the corpus fonts not listed have no such table |
| `<file>.cff-font.txt` | the font-test-data fonts the crate's tests read: `../cff-01/noto-serif-display-trimmed.ttf` and the fonts in this directory | the same walk | `port__ps__cff__font__test_fonts_match_read_fonts` |
| `cases.txt` | `fdselect <hex>` (FDSelect tables in each format, unsorted and repeated ranges, truncations); `cut <label> <n>` (every prefix of the noto, material-matrix and cantarell tables and of font-test-data's `cff2::EXAMPLE`); `bytes <label> axes=<n> <hex>` (synthesized CFF and CFF2 tables: SID and CID fonts, bad private DICT ranges, overflowing offsets, charsets, FDSelect formats 3 and 4, variation store offsets) | the FDSelect's font index of glyphs 0 to 47; the font's glyph count, subfont count, charset size and first subfont; the walk above | `port__ps__cff__font__cases_match_read_fonts`, which reads the `fdselect` and `bytes` inputs back from this file |

The fonts in this directory are font-test-data's (not published), copied
from the fontations repository at tag `read-fonts-v0.46.0`
(`font-test-data/test_data/ttf/`): `cantarell_vf_trimmed.ttf`,
`material_icons_subset.ttf`, `material_icons_subset_matrix.ttf`,
`NotoSansJP-Regular.subset.otf` (`ift::CFF_FONT`) and
`NotoSansJP-VF.subset.otf` (`ift::CFF2_FONT`).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. It
reads the fonts from this directory and `../cff-01/`.

`LastResort.otf`, the corpus's one system font with a CFF table, is read only
when its SHA-256 matches `../README.md`'s; without it, its `.cff-font.txt` and
its line in `fonts.txt` are not written, and the test skips it. The files need
making again when mln-rs moves to another read-fonts version, or when a font
joins the corpus.
