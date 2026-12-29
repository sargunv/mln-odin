# read_fonts glyf outline goldens

These files record what read-fonts 0.46.0's TrueType outline loader (`tables::glyf::outline`) builds. The
build matches `../README.md`: default features, with overflow checks off.
`port__tables__glyf__outline__goldens_match_read_fonts` (`../../tables_glyf_outline_load_test.odin`) builds
the same text through this package and compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.outline.txt` | One file per font of the shared corpus (`../README.md`), per variable macOS font, and per stand-in font. A file that does not parse records its error; otherwise each member records `OutlineTables::new` (or its error): units per em, which optional tables are present, the glyph count and the axis count. Then come the locations: the default, and with `gvar` and axes, -1, 0.3 (with the shared tuple scalars from `compute_scalars`) and 1 on every axis. At each location, the first 120 glyphs, plus the last glyph when there are more, and the one past the end. For each glyph: the `OutlinePlan` (`Debug`) or its error, then nine loads through `Buffers::from_bytes`: `Scale26Dot6` unscaled, at 12 and at 24 ppem; `ScaleF32` unscaled, at 12 and at 24 ppem; `Unscaled`; and `Scale26Dot6` hinted at 12 ppem (backward compatibility on, x offsets not rounded) and at 24 ppem (off, rounded). Each load gives the buffer lengths and packed size, then the points, flags, contours, phantom points, adjusted side bearing and advance, or the error; some also give the path commands, scanning backward or forward. The hinted loads add the zones the test hinter saw. That hinter moves every point right by one 26.6 unit and fails glyphs whose id is 10 modulo 11. 26.6 values and font units are written as integers, `f32` values as hex bits. Glyphs from 6 on fold each load's text into an FNV-1a 64. |
| `system-fonts.sha256` | The SHA-256 of `<font>.outline.txt` for each macOS font (`../README.md`). |
| `standin-*.ttf` | The stand-in fonts, which the Rust unit tests' ported versions read too. |

The stand-ins replace the unpublished `font-test-data` fonts that the Rust tests read:

- `standin-glyf-components.ttf`: `GLYF_COMPONENTS`. Two simple glyphs, then composites that cover offsets, a
  uniform scale, an x/y scale, a 2x2 transform, a glyph used twice, `ROUND_XY_TO_GRID`, `USE_MY_METRICS`,
  `SCALED_COMPONENT_OFFSET` and nesting.
- `standin-vazirmatn-var.ttf`: `VAZIRMATN_VAR`, and `COLRV0V1_VARIABLE` where the tests only need a variable
  font to load every glyph of. One axis, with an empty glyph, a varied simple glyph, a varied composite
  using its component's metrics, and more.
- `standin-cousine-hint-subset.ttf`: `COUSINE_HINT_SUBSET`. Instructed and uninstructed simple glyphs and
  composites.
- `standin-outlines-extended.ttf` and `standin-outlines-extended-metrics.ttf`:
  `extended::outlines_font(true, true, extended_metrics, false)`. `GLYF`/`LOCA` with 65538 glyphs, where
  glyphs 1 and 65536 are composites of the cubic square 65537. The second one's metrics are in `HHEA`/`HMTX`.

The oracle checks the Rust tests' expectations against the stand-ins before it writes anything.

The macOS fonts are `system-sfarmenian.ttf`, `system-notosansnagmundari.ttf` and `system-skia.ttf`. Each is
used only when its SHA-256 matches the recorded one. The test skips a font that is missing or differs,
and logs it.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the corpus.
