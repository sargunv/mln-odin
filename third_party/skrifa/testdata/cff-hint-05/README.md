# skrifa goldens: cff-hint-05 (the PostScript hinter)

What skrifa 0.49.0's PostScript hinter (`src/outline/cff/hint.rs`,
`HintedTransformingSink` and `scale_for_hinting` of `src/outline/cff/mod.rs`,
and `src/scaler/postscript.rs`) makes of command sequences and of whole
fonts, over read-fonts 0.46.0, built with overflow checks off as in mln-rs's
release builds. The tests compare every value bit for bit.

| File | What it holds | Test |
| --- | --- | --- |
| `hint-cases.txt` | 455 cases: a hinter's parameters, the `CommandSink` calls sent to it, and on the lines starting with `=` its hint state (scale, blue scale, flags, boost and zones) and the hinted commands. 260 `random-*` cases use plausible stems, masks, counter masks and blue zones, 160 `wild-*` cases arbitrary bits (arithmetic that wraps, inverted and overlapping zones, a scale of 0), 7 `full-*` cases have about as many edges as a hint map holds, and 28 `NotoSerifCJKjp-*` cases replay the calls the charstrings of 14 glyphs of that font make, with their subfonts' parameters. The test reads its inputs from this file | `port__outline__cff__hint__golden__hinter_matches_skrifa` in `../../outline_cff_hint_2_test.odin` |
| `subfonts.txt` | per font, size and location (`font` lines): each subfont's transform and hint state, with the error of the index past the last, and each glyph's subfont, width and commands as the hinter and the matrix sink leave them | `port__scaler__postscript__golden__subfonts_hint_as_skrifa` in `../../scaler_postscript_2_test.odin` |
| `draws.txt` | per font, at 13, 24 and 40.5 ppem and each location: the advance and path of each glyph drawn by `PostScriptHinter`, `none` past the last | `port__scaler__postscript__golden__hinter_draws_as_skrifa` in the same file, with the subfonts kept and read again for each glyph |

16.16 values are their bits in decimal, `f32` values their bits in hex.
Commands are `M x y`, `L x y`, `C cx0 cy0 cx1 cy1 x y`, `Z` (close) and `E`
(finish).

The fonts are the CFF and CFF2 fixtures of `crates/core/engine/tests/fixtures`,
the font-test-data fonts of `read_fonts/testdata/cff-01` and `cff-02`, and
`fonts/charstring_path_ops.ttf`, whose `Scaron` is an implied `seac` that
clears the hints between its parts. That one is font-test-data's (not
published), copied unchanged from github.com/googlefonts/fontations at tag
`read-fonts-v0.46.0` (`font-test-data/test_data/ttf/`).

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.
