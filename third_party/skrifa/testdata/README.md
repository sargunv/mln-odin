# skrifa goldens

What skrifa 0.49.0 (with read-fonts 0.46.0, as mln-rs's `Cargo.lock` builds
them), built with overflow checks off as in mln-rs's release builds, draws
from a corpus of fonts through `ScalerFont::hinted(font, ppem,
HintOptions::auto_fallback())`, the way mln-rs's text code builds its
scalers. The golden test `port__scaler__golden__scaler_draws_the_corpus_as_skrifa`
in `../scaler_test.odin` builds the same text through this package and
compares it exactly, reporting the first line that differs.

## Corpus

`golden_corpus` in `../scaler_test.odin` lists the fonts in this order:

- the fonts of `crates/core/engine/tests/fixtures/` and three Noto Sans
  subsets of `third_party/read_fonts/testdata/fonts/`;
- damaged copies of some of them: truncated files, and runs of bytes
  overwritten inside `fpgm`, `prep`, `glyf` and `CFF2`, so hinting and
  drawing fail;
- ten macOS system fonts (TrueType, CFF, collections, and variable fonts
  that the automatic hinter draws), used only when their SHA-256 matches
  the recorded one. The test skips a missing or different one, and logs it.
  Its lines would quote the font, so each file has one line in their place:
  the name, then `sha256:` and the digest of the lines, each ended by a line
  feed. When a digest differs, the test writes its text to
  `target/digest-mismatches/skrifa/`.

Each face is drawn at its default location and, for a variable font, also
at `wght=700`.

## Damaged fonts

`damage.tsv` holds 2000 cases that
`port__scaler__golden__damaged_fonts_draw_as_skrifa` makes from a seed: one of
38 small fonts, half of the TrueType ones with their programs hidden so that the
automatic hinter draws them, with up to four places overwritten or cut short, at
a random size and weight. Each row is the FNV-1a 64 of what skrifa then makes of
the font: characters it maps, advances through `MetadataProvider`, the hint
engine and outline source, and per glyph the linear advance and what drawing it
hinted (and for three glyphs unhinted) reports. The `damage_*` procs of the test
mirror the oracle, a Rust program, which prints the text behind a hash. The rows
are those of skrifa 0.50.0 with read-fonts 0.47.0.

## Parity goldens

`hinted.tsv` and `advances.tsv` stand in for skrifa's legacy `HintingInstance`
and `DrawSettings::unhinted`, which the tests of `src/scaler/tests.rs` compare a
scaler with and the Odin code does not have. Before it writes them the oracle makes
every comparison those Rust tests make, so a row is what both draw.

## Files

| File | What it holds |
| --- | --- |
| `hinted.tsv` | Per parity test (`case`), font, hinting options and size: whether the scaler hints, then per glyph the drawn metrics, dropout control and the FNV-1a 64 of the path's text (as `outlines.tsv` writes it), or the error, or `none`. The size is `none` in font units. |
| `damage.tsv` | Per case, the hash of what skrifa draws from a damaged font (above). |
| `advances.tsv` | For `autohinted_varied_advances_round_like_the_hinting_instance`: the hinted advance of each glyph of `CANTARELL_VF_TRIMMED` at each weight and size. |
| `fonts/*.ttf` | The fonts skrifa's tests read that `../../read_fonts/testdata` does not hold: `COUSINE_HINT_SUBSET`, `TTHINT_SUBSET`, `CVAR`, `NOTOSERIF_AUTOHINT_SHAPING` and `AVAR2_CHECKER` of the unpublished `font-test-data` crate, copied unchanged from the fontations repository at tag `read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`). |
| `fonts.tsv` | Per font, face and instance: the glyph count, the hint engine the scaler chose (or `none`) and its outline source. A face `Font` can't read is `no font`. |
| `outlines.tsv` | Per sampled glyph: the linear advance, then the outline source and either the drawn metrics, dropout control and path (`f32`s as IEEE bit patterns), or the `ScaleError`'s Display text. Glyphs are drawn at 24 ppem with scratch memory, every eighth also into 16- and 65536-byte buffers, and every fourth at 9.5 and 13 ppem. |

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
