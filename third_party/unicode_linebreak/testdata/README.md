# unicode_linebreak goldens

What unicode-linebreak 0.1.5, the version mln-rs's `Cargo.lock` pins, computes
as `break_property` and `linebreaks`, the calls mln-rs reaches (the engine's
line breaker, `crates/core/engine/src/text/line_breaks.rs`, calls
`linebreaks`). `lib_test.odin` makes the same calls with this package and
compares every result exactly.

Lines starting with `#` are comments; fields are separated by tabs.

`break_property.tsv` holds the class of every code point and of some `u32`s
past them (`port__lib__break_property_matches_unicode_linebreak`):

- `run`, first, last (hex), discriminant, class: every code point in
  first..=last has that class; the runs cover 0 to 0x10FFFF in order;
- `probe`, value (hex), discriminant, class: one `u32` past 0x10FFFF.

The class is the crate's `Debug` name, which this package's
`break_class_debug_names` holds.

`linebreaks.tsv` holds one row per text: group, the text's UTF-8 bytes in hex,
and the opportunities `linebreaks` yields, in order, as the byte offset
followed by `M` (Mandatory) or `A` (Allowed), separated by commas
(`port__lib__linebreaks_matches_unicode_linebreak`).

| Group | What it holds |
| --- | --- |
| `crate/doc` | The texts of the crate's doc examples. |
| `engine/line-breaks` | The labels of the engine's line breaking tests. |
| `edge` | The empty text, mandatory breaks (LF, CR, CR LF, NEL, VT, FF, LS, PS), zero width joiners and spaces, word joiners, emoji ZWJ and modifier sequences, regional indicators, numbers, punctuation and text in Hebrew, Arabic, Thai, Korean (jamo and syllables) and Japanese, soft hyphens, em dashes, combining marks, tags and variation selectors at the trie's high start, and the last code points. |
| `pairs/<separator>` | For every ordered pair of classes (but Surrogate, which no `char` has), the class's first code point, a separator (nothing, a space, two spaces, ZWJ, U+0301, a space and U+0301, ZWJ and a space), and the second class's last code point. |
| `random` | 3000 pseudo-random (xorshift64) texts of 1 to 16 characters drawn from each class's first, middle and last code point and the characters that steer the pair table. |
| `render-tests` | Label text from the render tests: every string under a `text-field` in a style (but an expression's operator) and every string under a GeoJSON `properties` object, in the styles and JSON assets of `tools/render-test/testdata` (both suites and the shared assets) and the plugins' render tests. Labels in vector tiles are not included. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. The
style spec's render suite must be downloaded first (`mise run` does it).

The files need making again when mln-rs moves to another unicode-linebreak
version, or the render tests' labels change.
