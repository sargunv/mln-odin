# read_fonts charmap goldens

What read-fonts 0.46.0's `model::Charmap` (`src/model/charmap.rs`) answers for a font, built as
`../README.md` says (default features, so without `agl`; overflow checks off).
`port__model__charmap__corpus_matches_read_fonts` (`../../model_charmap_test.odin`) builds the same text
through this package and compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.charmap.txt` | For each font of the shared corpus (`../README.md`), each font of `other_fonts` (`font-test-data`'s, then some of `../type1-01/` and `../cmap-01/`), the engine's `tests/fixtures/bare.cff` and each `fonts/synth-charmap-*.ttf`: the face count, then every face and one index past the last. Per face: the glyph count, `has_unicode`, `unicode_is_symbol`, `unicode_is_mac_roman`, `has_unicode_variants`; run-length lists (`<first code> <count> <first glyph> <mode>`: `+` glyphs go up by one, `=` they stay, `.` a run of one) of `map_unicode` over every codepoint to U+10FFFF plus probes up to `u32::MAX`, and of `unicodes`; for three batches (every seventh codepoint to U+11000, the same reversed, and what `unicodes` lists) the count `map_unicode_batched` returns and the FNV-1a 64 of the glyphs it writes; every item of `unicode_variants` and `map_unicode_variant` around them; per encoding its kind, `sfnt_index` and `sfnt_ids`, and the lists of `codes` and of `map_code` over the 16-bit codes, those next to the listed ones above, and the probes. A list equal to one before it in the same face is written as a reference to it (`codes = map`). |
| `system-fonts.sha256` | The SHA-256 of `<font>.charmap.txt` for each macOS font (`../README.md`). |
| `mutants.txt` | For each font of `mutant_fonts`, the FNV-1a 64 of the same dump of 8 mutants: the font cut short, or with one to four bytes overwritten, half of them near the start of a table (`mutant` in the oracle's `src/lib.rs`, `golden_mutant` in `../../golden.odin`). `port__model__charmap__mutants_match_read_fonts` compares it. |
| `fonts/cmap14_font1.ttf`, `cmap12_font1.ttf`, `cmap4_symbol_pua.ttf`, `cmap6.ttf`, `noto_color_emoji_flags.ttf`, `vorg.ttf` | The `font-test-data` fonts the crate's charmap tests read that no other directory here holds. The crate is not published: they are copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). The tests' other fonts are `../model-font-01/fonts/{tinos_subset,vazirmatn_var_trimmed}.ttf`, `../cff-01/noto-serif-display-trimmed.ttf`, `../cff-02/NotoSansJP-Regular.subset.otf` and `../type1-01/notoserif-regular.subset.pfb`. |
| `fonts/synth-charmap-*.ttf` | Edge cases the oracle writes, each a `maxp`, a `cmap` and a `DMAP` (or one of the two, or neither): symbol and Mac Roman subtables with and without a `DMAP` of the same or another kind, a record of every platform and encoding with `DMAP` overrides matched by kind and by identifier, variation sequences in both tables, a font with sequences but no nominal mapping, `DMAP` records that only their identifiers tell apart, and groups that run past the last glyph and past Unicode. |

The Odin code leaves out the native encoding of a standalone CFF font, so the goldens do too: `bare.cff` lists no
encoding.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the corpus or
`other_fonts`.
