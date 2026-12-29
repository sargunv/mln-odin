# read_fonts table provider goldens

What read-fonts 0.46.0's `TableProvider` accessors (`table_provider.rs`, head through varc; the `ift`
feature's are not built) return through a `FontRef`, built as `../README.md` says (default features,
overflow checks off). `port__table_provider__accessors_match_read_fonts`
(`../../table_provider_2_test.odin`) builds the same text through this package and compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.provider.txt` | For each font of the shared corpus (`../README.md`), each font of `other_fonts` (fonts under `../`, which carry the extended tables, glyph variations, CFF, COLR, bitmaps, DMAP, VARC and AAT tables the corpus lacks) and each `synth-provider-*.ttf`: the file's length and FNV-1a 64, then per member every accessor in `table_provider.rs`'s order. A table reads as the length and FNV-1a 64 of its offset data; the `Selected*` results name the chosen variant and its count; metrics tables give their record counts; `GlyphMetricRecords` its counts and the advance and side bearing of a few glyph ids; `loca` (with `is_long` None, false and true) its format and length; `selected_glyf_loca` both tables and what glyph 1 is; `cvt` its count and first values. Errors are read-fonts' Display text. |
| `system-fonts.sha256` | The SHA-256 of `<font>.provider.txt` for each macOS font (`../README.md`). |
| `synth-provider-*.ttf` | Edge cases the oracle writes: extended tables that exist but don't read (`malformed`), tables without the header, profile or `head` reading them needs (`orphans`), every extended table present and preferred (`extended`), GLYF without LOCA (`glyf-no-loca`) and LOCA without GLYF (`loca-no-glyf`). |
| `standins.provider.txt` | The same dump of every stand-in for the Rust tests' `font_test_data::extended` fonts (`metrics_font` and `outlines_font` over all their arguments), each headed by its call. The Odin tests build these fonts with their own port of the builders; the length and FNV-1a 64 of each file prove the two builders agree. |

The `font-test-data` crate the Rust tests read is not published. The oracle's `extended` module stands in
for its `extended` builders, and the oracle runs table_provider.rs's Rust tests against them before it
writes anything.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the
corpus.
