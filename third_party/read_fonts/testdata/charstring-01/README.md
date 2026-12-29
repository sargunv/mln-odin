# read_fonts goldens: charstring-01 (PostScript charstrings)

What read-fonts 0.46.0's `ps::charstring` module evaluates, built with overflow
checks off as in mln-rs's release builds.

Every file is a list of lines; results are indented by two spaces under the
input line they belong to. The golden tests in `../../ps_charstring_test.odin`
replay the input lines, compute the results through the Odin code and compare the
whole text with `golden_expect` (`../../golden.odin`). Fixed values are written
as their bits in hex (`%08x`), f32 values as `0x` and their bits, errors as
`model::Error`'s `Debug` name.

Each charstring is evaluated four times, in sections:

- `raw`: `evaluate` into a sink that writes every call (`m`, `l`, `c`, `z`,
  `hstem`, `vstem`, `hintmask`, `cntrmask`, `clear`, `finish`), then `= <width>`
  (`-` for none) or `= err <Error>`;
- `width`: `evaluate_width`;
- `path`: `evaluate` through a `TransformSink` (a skew matrix, scale
  `Transform::compute_scale(16.0, 1000)`) and a `NopFilterSink` into a
  `Vec<PathElement>` (`pm`, `pl`, `pq`, `pc`, `pz`), then the result;
- `bounds`: `evaluate` through `TransformSink(Transform::default())` and a
  `NopFilterSink` into a `ControlBoundsSink`.

| File | Inputs | Results | Test |
| --- | --- | --- | --- |
| `<font>.charstrings.txt`, listed in `fonts.txt` | each corpus font (`../README.md`) with a `CFF ` or `CFF2` table, per collection member: `font` (the INDEX and variation store offsets the test reads back), `glyph <member> <gid> subrs=<offset> vs=<index>`, and for CFF `seac <member> <base> <accent>` | every glyph through the tuple `CharstringContext` (CFF2's at nine coordinate sets, `coords <bits>`), and `seac`'s components through the charset and a synthesized `seac` charstring | `port__ps__charstring__font_charstrings_match_read_fonts`, which also checks that the corpus fonts not listed have no such table |
| `system-fonts.sha256` | the font itself | The SHA-256 of `<font>.charstrings.txt` for each macOS font (`../README.md`). | `port__ps__charstring__font_charstrings_match_read_fonts`, which also checks that the corpus fonts not listed have no such table |
| `noto-serif-display-trimmed.ttf.charstrings.txt` | `../cff-01/noto-serif-display-trimmed.ttf`, font-test-data's `NOTO_SERIF_DISPLAY_TRIMMED` | the same | `port__ps__charstring__noto_serif_display_matches_read_fonts` |
| `cases.txt` | synthesized, by hand and seeded: `case <1\|2> <plain\|mm> <-\|store index:coord bits> <hex>` (Type 1 or Type 2; a multiple master weight vector and `BuildCharArray` or none; a blend over the store of font-test-data's `cff2::EXAMPLE` or none), against fixed local and global subroutines and `seac` glyphs (the constants at the top of the oracle and the test); `transform <matrix> <scale\|-> <x> <y>` | the four sections; the transformed point | `port__ps__charstring__cases_match_read_fonts` |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

`LastResort.otf`, the corpus's one system font with a CFF table, is read only
when its SHA-256 matches `../README.md`'s; without it, its file and its line in
`fonts.txt` are not written, and the test skips it. The files need making again
when mln-rs moves to another read-fonts version, or when a font joins the
corpus.
