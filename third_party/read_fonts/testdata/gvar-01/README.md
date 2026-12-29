# read_fonts gvar goldens

These files record what read-fonts 0.46.0's `gvar` and `GVAR` code (`tables::gvar` and
`tables::gvar::deltas`) computes. The build matches `../README.md`: default features, with overflow
checks off. `port__tables__gvar__goldens_match_read_fonts` (`../../tables_gvar_test.odin`) builds the
same text through this package and compares it exactly.

## Files

| File | What it holds |
| --- | --- |
| `<font>.gvar.txt` | One file per font of the shared corpus (`../README.md`), per variable macOS font, and per stand-in font. It records the `glyf`/`loca` error, if any. Then it dumps `selected_gvar`, `gvar` and `GVAR` in turn, or each one's error. A table's dump gives its header fields, its shared tuples and `glyph_variation_data_for_range(0..4)`. It gives `compute_scalars` (into a buffer two longer than the shared tuples) at each coordinate set. The coordinate sets are -1, -0.5, 0, 0.3 and 1 on every axis, and, with more than one axis, -1, -0.5, 0.3 and 1 on each axis alone. Then come the first 40 glyphs, plus the last glyph and the one past it when there are more. For each glyph: `data_for_gid`, `glyph_variation_data` and, at each coordinate set, `phantom_point_deltas` plain and `_with_scalars`. A simple glyph also gets `simple_deltas` for `i32` points into `Fixed` and `simple_deltas_with_scalars` for `f32` points into `f32`, over its own points and four zeroed phantom points. An empty glyph is treated as a simple glyph of only the phantom points. A composite glyph gets `composite_deltas` (`Fixed`) and `composite_deltas_with_scalars` (`f32`). Fixed values are written as bits, `f32` values as hex bits. The macOS fonts fold each glyph's lines into `glyph <gid> lines <n> fnv=<FNV-1a 64>`. |
| `system-fonts.sha256` | The SHA-256 of `<font>.gvar.txt` for each macOS font (`../README.md`). |
| `synth-gvar-*.gvar.txt` | The stand-in fonts' dumps. Each starts with the stand-in's length and FNV-1a 64, so the test also checks that the Odin builders produce the oracle's bytes. |

The stand-ins replace the unpublished `font-test-data` fonts that the Rust tests read:

- `vazirmatn`: `VAZIRMATN_VAR`'s glyphs 0 to 3, the deltas the tests check, and three more glyphs (an intermediate, embedded-peak tuple and shared point numbers, a composite, and an empty glyph with data).
- `use-my-metrics`: `gvar::USE_MY_METRICS`.
- `extended-*` and `legacy`: `extended::gvar`, in each offset width, with and without a serialized data offset past 0xFFFF.
- `both` and `extended-cut-20`/`-21`: the selection cases of `extended_gvar_selection_and_malformed_headers`.
- `extended-overflow`, `embedded-peak` and `data-overflow`: the tables of the Rust tests of those names.

The oracle checks the Rust tests' expectations against the stand-ins before it writes anything.

The macOS fonts are `system-sfarmenian.ttf`, `system-notosansnagmundari.ttf` and `system-skia.ttf`. Each is
used only when its SHA-256 matches the recorded one. The test skips a font that is missing or differs,
and logs it.

## Oracle

The oracle, the Rust program that wrote these files, is not in this tree.

The files need making again when mln-rs moves to another read-fonts version, or when a font joins the corpus.
