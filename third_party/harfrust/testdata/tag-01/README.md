# harfrust tag-01 goldens

What harfrust 0.15.0 (default features, read-fonts 0.46.0, as mln-rs's
`Cargo.lock` builds them) does in `src/tag.rs` and `src/tag_table.rs`: the
OpenType script and language-system tags of scripts and BCP 47 languages.
`../../tag_test.odin` runs the same rows through this package and compares
every value exactly.

`tags.tsv` holds one row per line, its fields separated by tabs. The first
field is the row's kind. In a string, `%xx` is the byte xx (hex). A script is
its ISO 15924 tag, `-` for none; a list of tags is eight hex digits per tag,
separated by spaces, `-` for an empty list.

| Kind | Fields |
| --- | --- |
| `script` | `Script::tags_for_language` without a language: the script, its tags. One row per `Script` constant, one for no script, and scripts only `from_iso15924_tag` makes. |
| `language` | `Script::tags_for_language`: the language, the script, the script tags, the language tags. The languages are every entry of `OPEN_TYPE_LANGUAGES` (those its source comments out included), forms that reach and just miss each test of `tags_from_complex_language`, well-formed, private-use and malformed languages written out in the oracle, then 3,000 random ones. |
| `cross_language`, `cross` | The languages every script is crossed with; then per script a 64-bit FNV-1a hash (offset basis `0xcbf29ce484222325`, prime `0x100000001b3`) over all of them in order: the script tags' bytes, `ff`, the language tags' bytes, `ff`. |
| `matches` | Two strings and a count, then `lang_matches`, `subtag_matches` and `strncmp` of them as three digits. |
| `tag` | Bytes, then of their `Tag::from_bytes_lossy`: `as_u32`, `is_null`, `to_uppercase`; then `default_language`. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree. A
debug build also checks the crate's debug assertions and integer overflow on
every row.
