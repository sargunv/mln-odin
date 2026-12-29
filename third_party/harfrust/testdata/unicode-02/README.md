# harfrust Unicode and normalizer goldens

What harfrust 0.15.0's private Unicode properties (`src/unicode/mod.rs`, over
its built-in tables), sorts and bit fields (`src/algs.rs`) and normalizer
(`src/normalize.rs`) compute. `../../unicode_test.odin` runs the same
operations through this package and compares every row exactly. Whole shaping
runs are covered by the goldens one directory up, scripts by `../scripts.tsv`.

Fields are separated by tabs. Numbers are decimal and code points hexadecimal
unless said otherwise; `-` is Rust's `None`.

## `properties.tsv`

Property, first code point, value. A value holds up to the property's next row,
the last one up to `110010`: past the end of Unicode. The properties are
`CharExt`'s, booleans as digits, and `decompose`: `a:b:ab` where `ab` is what
`a` and `b` compose to, or `a` for a single code point; `hangul` stands for a
Hangul syllable.

## `cases.tsv`

A case's kind, input and output.

- `past_end`: a property's name and a value past the last code point, then the
  property.
- `compose`: a second code point, then `a:ab` for every first one in
  `0..3400`, `11000..12000` and `16000..17000` it composes with. The second
  code points are all that a decomposition has, and some that none has.
- `compose_pair`: two code points, then what they compose to.
- `hangul_compose_lv`, `hangul_compose_lvt`: the first and past-the-last code
  points of two ranges, then the 64-bit FNV-1a hash (offset basis
  `0xcbf29ce484222325`, prime `0x100000001b3`) of what each pair composes to, 0
  for none, as little-endian 32-bit integers.
- `hangul_decompose`: a range, then the hash of both parts of each code point's
  decomposition.
- `category`: a general category, then `is_mark` and `is_letter`, and `flag` and
  `flag_unsafe` in hexadecimal; `-` where `flag` would overflow.
- `category_range`: a first and last category, then the set of categories
  `in_range_inclusive` holds for, a hexadecimal bit set.
- `flag`, `flag64`, `flag_past_end`: a shift, then `rb_flag` and
  `rb_flag_unsafe`, `rb_flag64` and `rb_flag64_unsafe`, or both unsafe ones, in
  hexadecimal.
- `encode`: three hexadecimal numbers, then `HB_CODEPOINT_ENCODE3` and its three
  parts decoded, and the same of `HB_CODEPOINT_ENCODE3_11_7_14`.
- `sort`, `stable_sort`: the keys, then the index each item of the sorted output
  had: `sort_unstable_by`'s order of equal items is part of the result.

## `normalize.tsv`

`normalize` of a buffer whose Unicode properties are set, on a plan with only a
shaper: the font; the shaper's normalization mode; its hooks (`d`, `c` and `r`
are the decompose, compose and reorder hooks of the oracle, which the test
repeats); `has_gpos_mark`; the buffer's cluster level, longest length, invisible
glyph and not-found variation selector glyph; the text as `character:cluster`;
then whether it returned `Some`, whether the buffer is still successful, its
scratch flags (hexadecimal) and its glyphs as `glyph:mask:cluster:vars0:vars1`,
hexadecimal but for the cluster.

`fonts/` holds synthetic fonts of nothing but a `cmap`, which the oracle builds:
`full.ttf` covers the texts' characters, `decomposed.ttf` only those that do not
decompose and no space, `precomposed.ttf` no combining marks and few spaces,
`sparse.ttf` half of `full.ttf`'s by chance, and `variants.ttf` has variation
sequences as well. The other fonts are mln-rs's:
`unpositioned-marks.ttf` of `crates/core/engine/tests/fixtures`, and the Noto
Sans subsets of `tools/render-test/testdata/assets/glyphs`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
