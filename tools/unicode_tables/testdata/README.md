# unicode_tables goldens

Samples of the tables that the third-party crates mln-rs's `Cargo.lock` pins and
the pinned Rust toolchain's standard library ship in their source, which their
own generators wrote from the UCD:

| File | Crate | Unicode | Tests |
| --- | --- | --- | --- |
| `unicode_bidi.txt` | unicode-bidi 0.3.18 (`src/char_data/tables.rs`) | 16.0.0 | `port__unicode_bidi__tables_equal_the_crates` |
| `unicode_linebreak.txt` | unicode-linebreak 0.1.5 (`src/tables.rs`) | 15.0.0 | `port__unicode_linebreak__tables_equal_the_crates` |
| `unicode_properties.txt` | unicode-properties 0.1.5 (`src/tables.rs`) | 18.0.0 | `port__unicode_properties__tables_equal_the_crates` |
| `unicode_segmentation.txt` | unicode-segmentation 1.14.0 (`src/tables.rs`, `grapheme` and `is_incb_linker`) | 18.0.0 | `port__unicode_segmentation__tables_equal_the_crates` |
| `regex_syntax.txt` | regex-syntax 0.8.11 (`src/unicode_tables/*.rs`, the modules regex compiles) | 16.0.0 | `port__regex_syntax__tables_equal_the_crates` |
| `support.txt` | Rust 1.99.1's core (`library/core/src/unicode/unicode_data.rs`) | 17.0.0 | `port__support__tables_equal_the_standard_librarys` |

Each file holds sections `table <name> <count>`, where `<count>` is the number
of entries the crate's table has, followed by `<index> <entry>` lines for a
sample of them: every `count / 48`-th entry and the last. `#` lines are
comments. Entries spell enum variants with their Rust names and numbers in
lowercase hex (code points) or decimal (trie and pair-table values):

- unicode_bidi: `version`, `bidi_class` (the `BidiClass` variants in order),
  `bidi_class_table` (`<first> <last> <class>`) and `bidi_pairs_table`
  (`<opening> <closing> <decomposition or ->`).
- unicode_linebreak: `version`, `break_prop_trie_high_start`,
  `break_prop_trie_index`, `break_prop_trie_data`, `pair_table` (row by row)
  and `break_property_fnv1a`, the FNV-1a 64 of `break_property(c) as u8` over
  every code point 0 to U+10FFFF.
- unicode_properties: `version` and `general_category`
  (`<first> <last> <category>`).
- unicode_segmentation: `version`, `grapheme_cat_table` (`<first> <last>
  <category>`), `grapheme_cat_table_fnv1a` (the FNV-1a 64 of all its entries,
  each followed by a newline), `grapheme_cat_lookup` and `is_incb_linker`
  (`<first> <last>`).
- regex_syntax: per module, `<module>.header` (the ucd-generate command line
  and the Unicode version its header names), then its tables by Rust name:
  `<module>.BY_NAME` (`<name> <table length> <table digest>`), each range
  table (`<first> <last>`), `case_folding_simple.CASE_FOLDING_SIMPLE`
  (`<char> <folds,..>`), `property_names.PROPERTY_NAMES` (`<name>
  <canonical>`), `property_values.PROPERTY_VALUES` (`<property> <length>
  <digest>`) and each property's values (`property_values.<property>`:
  `<name> <canonical>`). Its samples are every `count / 8`-th entry and the
  last, and its last table, `fnv1a`, holds every other table's digest: the
  FNV-1a 64 of its entries, each followed by a newline. regex-automata
  0.4.18's `util/unicode_data/perl_word.rs` is the same file as
  regex-syntax's `perl_word.rs` (the oracle checks it), so `perl_word.PERL_WORD`
  covers it.
- support: `version`; for each set of characters `<set>.runs` (`<first offset>
  <bound>`) and `<set>.offsets`; for `Lowercase` and `Uppercase` the bitset's
  `chunk_map`, `chunks`, `words` (hexadecimal) and `derived` (`<word>
  <transform>`, the transform packed into a byte); `white_space_map`; and for
  `to_lower` and `to_upper` in planes 0 and 1 `ranges` (`<first> <last> <step>
  <delta>`) and `expansions` (`<from> <to> <to> <to or 0>`).

The tests build the tables from the pinned UCD files and check every sampled
entry and every count. Setting `MLN_UNICODE_TABLES_GOLDEN` to a directory of
full goldens (made with `--full`) checks every entry instead.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another version of one of these
crates or of Rust, together with the version the tool pins (`main.odin`).
