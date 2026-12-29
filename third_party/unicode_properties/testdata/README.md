# unicode_properties goldens

What unicode-properties 0.1.5, the version mln-rs's `Cargo.lock` pins, with
only the `general-category` feature that mln-rs's workspace enables, answers
through the API mln-rs reaches: `UNICODE_VERSION`, and
`UnicodeGeneralCategory`'s `general_category`, `general_category_group` and
`is_letter_cased` on `char` (mln_style's `i18n.rs`, mln_engine's
`text/shaper.rs` and `text/arabic.rs`). `lib_test.odin`'s
`port__lib__general_category_equals_the_crates` asks this package the same
questions and compares every answer exactly.

`general_category.tsv` covers every `char`, so it covers every character mln-rs's styles, fixtures and tests feed the crate. Lines starting with
`#` are comments; fields are separated by tabs:

- one `version` row: `UNICODE_VERSION`'s major, minor and update numbers;
- then every maximal run of consecutive code points, from U+0000 to U+10FFFF
  with the surrogates (U+D800 to U+DFFF, which are not `char`s) left out, whose
  characters share one answer: `<first> <last> <category> <group> <cased>`,
  code points in lowercase hex, `GeneralCategory` and `GeneralCategoryGroup` by
  their Rust variant names (an Odin member's name without underscores), and
  `is_letter_cased` as `true` or `false`.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another unicode-properties
version, together with the Unicode version `tools/unicode_tables` pins for it
(`main.odin`'s `UNICODE_PROPERTIES_VERSION`).
