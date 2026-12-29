# font_types goldens

What font-types 0.12.7 (features `bytemuck` and `std`, as read-fonts 0.46.0
enables them in mln-rs's `Cargo.lock`), built with overflow checks off as in
mln-rs's release builds, computes for each input. The tests in
`../fixed_test.odin` replay every line through this package and compare the
text exactly.

| File | What it holds | Tests |
| --- | --- | --- |
| `scalars.tsv` | One line per operation: `op<TAB>argument...<TAB>result`. Integers are decimal, floats their IEEE bits as `0x` hex, byte strings lowercase hex, a failed checked operation `None`, text Rust's Display/Debug output (errors as `Err <Display>`). Inputs are edge values and seeded pseudo-random ones (xorshift64*), plus the table tags of every `*.ttf`, `*.otf` and `*.ttc` file `git ls-files` lists in mln-rs. Ops: the fixed-point types' arithmetic, rounding, float and integer conversions, delta application and shortest-decimal Display (`f2dot14.*` ... `f48dot16.*`, `fword.*`, `ufword.*`); `Int24`, `Uint24`, glyph and name identifiers (`int24.*`, `uint24.*`, `glyphid*`, `nameid.*`); `Tag` parsing, validation, Display, Debug and order (`tag.*`); versions (`version16dot16.*`, `majorminor.*`, `u16.compatible`); `BigEndian<T>` reads, order, Display and Debug of every scalar (`be.*`); `Point`, `BoundingBox` and `Matrix` over `f32`, `f64`, `i32`, `Fixed` and `F26Dot6` (`point_*`, `bbox_*`, `matrix_*`). | `port__fixed__fixed_point_matches_font_types`, `port__int24__integers_and_ids_match_font_types`, `port__tag__tags_match_font_types`, `port__version__versions_match_font_types`, `port__raw__big_endian_reads_match_font_types`, `port__point__geometry_matches_font_types` |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another font-types version, or
when a font is added to the repository (its new table tags then join the
corpus).
