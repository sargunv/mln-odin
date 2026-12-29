# read_fonts goldens: ps-01 (PostScript numbers, matrices, hinting, encodings)

What read-fonts 0.46.0's `ps` module (`num.rs`, `transform.rs`,
`hinting.rs`, `encoding.rs`, `string.rs`, `charmap.rs`) computes, built with
overflow checks off as in mln-rs's release builds.

Every file is a list of input lines, each followed by its results on lines
indented by two spaces. The golden tests in `../../ps_num_test.odin` read the
input lines back, compute the results through the Odin code, and compare the
whole text with `golden_expect` (`../../golden.odin`).

The parsers are crate-private in Rust, so the oracle reaches them through the
public DICT readers: `ps::cff::dict::tokens` runs `parse_int`,
`BcdComponents::parse` and `BcdComponents::value`; `ps::cff::dict::entries` with
a `FontMatrix` operator runs `parse_fixed_dynamic`,
`BcdComponents::dynamically_scaled_value`, `ScaledFontMatrix::parse` and
`is_degenerate`. Fixed values are written as their bits in hex.

| File | Inputs | Results | Test |
| --- | --- | --- | --- |
| `numbers.txt` | `case <hex>`: DICT operand bytes, synthesized: every integer encoding and its truncations, operators and escapes between operands, real numbers at FreeType's limits (number limit, integer and fraction lengths, exponent overflow, reserved and missing nibbles), and 3000 seeded random nibble strings, some cut short or followed by an operand | each token: `int`, `bcd` (the `Debug` text of `BcdComponents`, `value(false)`, `value(true)`), `op` (its bytes) or `err` | `port__ps__num__numbers_match_read_fonts` |
| `matrices.txt` | `matrix <hex>`: FontMatrix operands and the operator, from fonts' usual values, degenerate and out-of-range scalings, too few and too many operands, and 1500 seeded cases (half sharing one decimal exponent); `combine` and `normalize` of 1000 seeded `ScaledFontMatrix` pairs | the scaled matrix and its scale, or `none` | `port__ps__transform__matrices_match_read_fonts` |
| `transforms.txt` | `scale <ppem f32 bits> <upem>` over edge values (NaN, infinities, saturating products, `upem` below 1); `hmetric <matrix> <scale or none> <metric>`, 2000 seeded | `Transform::compute_scale`, `Transform::transform_h_metric` | `port__ps__transform__transforms_match_read_fonts` |
| `hinting.txt` | `blues`/`snaps <values>`: 200 seeded lists of 0 to 31 values; `params default` | `Blues::new(..).values()`, `StemSnaps::new(..).values()`, `HintingParams::default()` | `port__ps__hinting__hinting_matches_read_fonts` |
| `encodings.txt` | `encoding <Standard\|Expert\|IsoLatin1> <code>` for every code; `sid <n>` for 0 to 400 and edge ids; `sid_from_i32 <v>` | `PredefinedEncoding::name` and `sid`; `Sid::resolve_standard`; `Sid::from(i32)` | `port__ps__encoding__encodings_match_read_fonts` |
| `<font>.ps.txt`, listed in `fonts.txt` | `dict <label> <hex>`: the Top DICT, Font DICTs and Private DICTs of each corpus font with a `CFF ` or `CFF2` table (`../README.md`'s corpus; the bytes are copied in, so the test needs neither the font nor a CFF reader, but for a macOS font, which it reads); `matrix <hex>`: each FontMatrix's operands since the operator before it | the tokens, as in `numbers.txt`; the scaled matrix | `port__ps__num__font_dicts_match_read_fonts` |
| `system-fonts.sha256` | the font itself | The SHA-256 of `<font>.ps.txt` for each macOS font (`../README.md`). | `port__ps__num__font_dicts_match_read_fonts` |
| `charmap.txt` | `charmap <glyph names>` (glyph `i` named by the `i`th) and `mapping <char>:<glyph> ...`, the entries `UnicodeCharmap::from_glyph_names` builds for them: the cases of read-fonts' `search_and_walk_match_freetype` test and its other charmap tests, then 300 seeded lists | `UnicodeCharmap::map` for zero, each entry's base character less one, the base, the base plus one and the entry's value, U+10FFFF and `u32::MAX` | `port__ps__charmap__charmap_matches_read_fonts`; the walk of `port__ps__charmap__tests__search_and_walk_match_freetype` also reads its charmaps here |

`charmap.txt` needs read-fonts' `agl` feature, which mln-rs does not enable (so
in mln-rs a charmap is always empty, and the Odin code has no `from_glyph_names`):
the Odin test builds each charmap from its `mapping` line. Its oracle is a
separate crate so that the feature reaches no other golden.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

`LastResort.otf`, the corpus's one system font with a CFF table, is read only
when its SHA-256 matches `../README.md`'s; without it, its `.ps.txt` and its
line in `fonts.txt` are not written. The files need making again when mln-rs
moves to another read-fonts version, or when a font joins the corpus.
