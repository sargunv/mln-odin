# Third-party code and data

The port, like mln-rs, is under the BSD 2-Clause License,
[LICENSE.md](LICENSE.md). It also has code and data from other projects, under
terms of their own.

## Code

Each package below has code ported from the crates beside it. A `third_party`
package has its main crate's license files in its directory, and those of any
other crate in `licenses/<crate>/` there; `support`, `support/testkit`, `sys/*`
and `tools/unicode_tables` have theirs in `licenses/<crate>/`. The files are the
upstream projects' own, unchanged, but for the MIT texts of `objc2` and
`dispatch2`: that project has no license's text in its repository, so they are
the standard text with the crates' authors as the copyright holders.
[`rust_files.tsv`](rust_files.tsv) names the crate that each file comes from,
and its second table where each crate's license files are and what is unusual
about them.

| Package                             | Upstream crate                          | License                                                 | Repository                                            |
| ----------------------------------- | --------------------------------------- | ------------------------------------------------------- | ----------------------------------------------------- |
| `third_party/ab_glyph_rasterizer`   | `ab_glyph_rasterizer` 0.1.10            | Apache-2.0                                              | <https://github.com/alexheretic/ab-glyph>             |
| `third_party/blazediff`             | `blazediff` 8.1.3                       | MIT                                                     | <https://github.com/teimurjan/blazediff>              |
| `third_party/blazediff`             | `blazediff-shared` 8.0.0                | MIT                                                     | <https://github.com/teimurjan/blazediff>              |
| `third_party/brotli_decompressor`   | `brotli-decompressor` 6.4.2             | BSD-3-Clause OR MIT                                     | <https://github.com/dropbox/rust-brotli-decompressor> |
| `third_party/buffa`                 | `buffa` 0.9.2                           | Apache-2.0                                              | <https://github.com/anthropics/buffa>                 |
| `third_party/cheap_ruler`           | `cheap-ruler` 0.4.0                     | ISC                                                     | <https://github.com/vipera/cheap-ruler-rs>            |
| `third_party/earcut`                | `earcut` 0.4.13                         | MIT OR Apache-2.0                                       | <https://github.com/georust/earcut>                   |
| `third_party/etagere`               | `etagere` 0.3.1                         | MIT OR Apache-2.0                                       | <https://github.com/nical/etagere>                    |
| `third_party/etagere`               | `euclid` 0.22.14                        | MIT OR Apache-2.0                                       | <https://github.com/servo/euclid>                     |
| `third_party/fast_hilbert`          | `fast_hilbert` 2.1.0                    | MIT                                                     | <https://github.com/becheran/fast-hilbert>            |
| `third_party/fast_mvt`              | `fast-mvt` 0.8.1                        | MIT OR Apache-2.0                                       | <https://github.com/nyurik/fast-mvt>                  |
| `third_party/fastpfor`              | `fastpfor` 0.10.1                       | MIT OR Apache-2.0                                       | <https://github.com/jjcfrancisco/fastpfor>            |
| `third_party/font_types`            | `font-types` 0.12.7                     | MIT OR Apache-2.0                                       | <https://github.com/googlefonts/fontations>           |
| `third_party/fsst`                  | `fsst-rs` 0.7.0                         | Apache-2.0                                              | <https://github.com/spiraldb/fsst>                    |
| `third_party/geo_index`             | `geo-index` 0.4.0                       | MIT OR Apache-2.0                                       | <https://github.com/kylebarron/geo-index>             |
| `third_party/geo_types`             | `geo-types` 0.7.21                      | MIT OR Apache-2.0                                       | <https://github.com/georust/geo>                      |
| `third_party/geojson`               | `geojson` 1.0.0                         | MIT OR Apache-2.0                                       | <https://github.com/georust/geojson>                  |
| `third_party/glam`                  | `glam` 0.34.4                           | MIT OR Apache-2.0                                       | <https://github.com/bitshifter/glam-rs>               |
| `third_party/gpu_allocator`         | `gpu-allocator` 0.28.0                  | MIT OR Apache-2.0                                       | <https://github.com/Traverse-Research/gpu-allocator>  |
| `third_party/harfrust`              | `harfrust` 0.16.2                       | MIT                                                     | <https://github.com/harfbuzz/harfrust>                |
| `third_party/httpdate`              | `httpdate` 1.0.4                        | MIT OR Apache-2.0                                       | <https://github.com/pyfisch/httpdate>                 |
| `third_party/httpmock`              | `httpmock` 0.9.1                        | MIT                                                     | <https://github.com/httpmock/httpmock>                |
| `third_party/i_float`               | `i_float` 5.1.0                         | MIT                                                     | <https://github.com/iShape-Rust/iFloat>               |
| `third_party/i_float`               | `libm` 0.2.16                           | MIT                                                     | <https://github.com/rust-lang/compiler-builtins>      |
| `third_party/i_key_sort`            | `i_key_sort` 0.12.0                     | MIT                                                     | <https://github.com/iShape-Rust/iKeySort>             |
| `third_party/i_overlay`             | `i_overlay` 9.5.0                       | MIT OR Apache-2.0                                       | <https://github.com/iShape-Rust/iOverlay>             |
| `third_party/i_shape`               | `i_shape` 5.0.0                         | MIT                                                     | <https://github.com/iShape-Rust/i_shape>              |
| `third_party/i_tree`                | `i_tree` 0.20.0                         | MIT                                                     | <https://github.com/iShape-Rust/iTree>                |
| `third_party/image_webp`            | `image-webp` 0.2.5                      | MIT OR Apache-2.0                                       | <https://github.com/image-rs/image-webp>              |
| `third_party/kurbo`                 | `kurbo` 0.13.2                          | Apache-2.0 OR MIT                                       | <https://github.com/linebender/kurbo>                 |
| `third_party/mlt_core`              | `mlt-core` 0.29.0                       | MIT OR Apache-2.0                                       | <https://github.com/maplibre/maplibre-tile-spec>      |
| `third_party/mlt_core`              | `hilbert_2d` 1.1.0                      | MIT OR Apache-2.0                                       | <https://github.com/hbertoduarte/hilbert_2d>          |
| `third_party/mlt_core`              | `integer-encoding` 4.1.0                | MIT                                                     | <https://github.com/dermesser/integer-encoding-rs>    |
| `third_party/mlt_core`              | `union-find` 0.4.4                      | MIT OR Apache-2.0                                       | <https://github.com/gifnksm/union-find-rs>            |
| `third_party/mlt_core`              | `zigzag` 0.1.0                          | MIT                                                     | <https://github.com/That3Percent/zigzag>              |
| `third_party/opening_hours`         | `opening-hours` 2.1.6                   | MIT OR Apache-2.0                                       | <https://github.com/remi-dupre/opening-hours-rs>      |
| `third_party/opening_hours`         | `compact-calendar` 2.1.6                | MIT OR Apache-2.0                                       | <https://github.com/remi-dupre/opening-hours-rs>      |
| `third_party/opening_hours_syntax`  | `opening-hours-syntax` 2.1.6            | MIT OR Apache-2.0                                       | <https://github.com/remi-dupre/opening-hours-rs>      |
| `third_party/opening_hours_syntax`  | `chrono` 0.4.46                         | MIT OR Apache-2.0                                       | <https://github.com/chronotope/chrono>                |
| `third_party/opening_hours_syntax`  | `pest` 2.9.7                            | MIT OR Apache-2.0                                       | <https://github.com/pest-parser/pest>                 |
| `third_party/percent_encoding`      | `percent-encoding` 2.3.2                | MIT OR Apache-2.0                                       | <https://github.com/servo/rust-url>                   |
| `third_party/pmtiles`               | `pmtiles` 0.28.1                        | MIT OR Apache-2.0                                       | <https://github.com/stadiamaps/pmtiles-rs>            |
| `third_party/raw_window_handle`     | `raw-window-handle` 0.6.2               | MIT OR Apache-2.0 OR Zlib                               | <https://github.com/rust-windowing/raw-window-handle> |
| `third_party/raw_window_metal`      | `raw-window-metal` 1.1.0                | MIT OR Apache-2.0                                       | <https://github.com/rust-windowing/raw-window-metal>  |
| `third_party/read_fonts`            | `read-fonts` 0.47.0                     | MIT OR Apache-2.0                                       | <https://github.com/googlefonts/fontations>           |
| `third_party/regex`                 | `regex` 1.13.2                          | MIT OR Apache-2.0                                       | <https://github.com/rust-lang/regex>                  |
| `third_party/regex`                 | `regex-automata` 0.4.19                 | MIT OR Apache-2.0                                       | <https://github.com/rust-lang/regex>                  |
| `third_party/regex`                 | `regex-syntax` 0.8.12                   | MIT OR Apache-2.0                                       | <https://github.com/rust-lang/regex>                  |
| `third_party/rusqlite`              | `rusqlite` 0.40.2                       | MIT                                                     | <https://github.com/rusqlite/rusqlite>                |
| `third_party/serde_json`            | `serde_json` 1.0.157                    | MIT OR Apache-2.0                                       | <https://github.com/serde-rs/json>                    |
| `third_party/serde_json`            | `serde_json_borrow` 0.9.0               | MIT                                                     | <https://github.com/PSeitz/serde_json_borrow>         |
| `third_party/skrifa`                | `skrifa` 0.50.0                         | MIT OR Apache-2.0                                       | <https://github.com/googlefonts/fontations>           |
| `third_party/unicode_bidi`          | `unicode-bidi` 0.3.18                   | MIT OR Apache-2.0                                       | <https://github.com/servo/unicode-bidi>               |
| `third_party/unicode_linebreak`     | `unicode-linebreak` 0.1.5               | Apache-2.0                                              | <https://github.com/axelf4/unicode-linebreak>         |
| `third_party/unicode_properties`    | `unicode-properties` 0.1.5              | (MIT OR Apache-2.0) AND Unicode-3.0                     | <https://github.com/unicode-rs/unicode-properties>    |
| `third_party/unicode_segmentation`  | `unicode-segmentation` 1.14.0           | MIT OR Apache-2.0                                       | <https://github.com/unicode-rs/unicode-segmentation>  |
| `third_party/vello_common`          | `vello_common` 0.5.0                    | Apache-2.0 OR MIT                                       | <https://github.com/linebender/vello>                 |
| `third_party/vello_common`          | `fearless_simd` 1.4.0                   | Apache-2.0 OR MIT                                       | <https://github.com/linebender/fearless_simd>         |
| `third_party/vello_common`          | `peniko` 0.6.1                          | Apache-2.0 OR MIT                                       | <https://github.com/linebender/peniko>                |
| `third_party/wuff`                  | `wuff` 0.2.10                           | MIT                                                     | <https://github.com/nicoburns/wuff>                   |
| `support`                           | `objc2` 0.6.5                           | MIT                                                     | <https://github.com/madsmtm/objc2>                    |
| `support`                           | Rust's `core`, `alloc` and `std` 1.99.1 | MIT OR Apache-2.0, and Unicode-3.0 for core/src/unicode | <https://github.com/rust-lang/rust>                   |
| `support`                           | `tracing` 0.1.45                        | MIT                                                     | <https://github.com/tokio-rs/tracing>                 |
| `support`                           | `tracing-core` 0.1.37                   | MIT                                                     | <https://github.com/tokio-rs/tracing>                 |
| `support`                           | `tracing-subscriber` 0.3.24             | MIT                                                     | <https://github.com/tokio-rs/tracing>                 |
| `support/testkit`                   | `approx` 0.5.1                          | Apache-2.0                                              | <https://github.com/brendanzab/approx>                |
| `support/testkit`                   | `proptest` 1.12.0                       | MIT OR Apache-2.0                                       | <https://github.com/proptest-rs/proptest>             |
| `support/testkit`                   | `tempfile` 3.27.0                       | MIT OR Apache-2.0                                       | <https://github.com/Stebalien/tempfile>               |
| `sys/darwin`                        | `brotli-decompressor` 6.4.2             | BSD-3-Clause OR MIT                                     | <https://github.com/dropbox/rust-brotli-decompressor> |
| `sys/darwin`                        | `dispatch2` 0.3.1                       | Zlib OR Apache-2.0 OR MIT                               | <https://github.com/madsmtm/objc2>                    |
| `sys/darwin`                        | `libc` 0.2.192                          | MIT OR Apache-2.0                                       | <https://github.com/rust-lang/libc>                   |
| `sys/darwin`                        | `objc2` 0.6.5                           | MIT                                                     | <https://github.com/madsmtm/objc2>                    |
| `sys/darwin`                        | `objc2-core-video` 0.3.2                | Zlib OR Apache-2.0 OR MIT                               | <https://github.com/madsmtm/objc2>                    |
| `sys/darwin`                        | `objc2-io-surface` 0.3.2                | Zlib OR Apache-2.0 OR MIT                               | <https://github.com/madsmtm/objc2>                    |
| `sys/sqlite3`                       | `libsqlite3-sys` 0.38.2                 | MIT                                                     | <https://github.com/rusqlite/rusqlite>                |
| `tools/unicode_tables`              | Rust's `core`, `alloc` and `std` 1.99.1 | MIT OR Apache-2.0, and Unicode-3.0 for core/src/unicode | <https://github.com/rust-lang/rust>                   |
| `tools/unicode_tables`              | `ucd-generate` 0.3.1                    | MIT OR Apache-2.0                                       | <https://github.com/BurntSushi/ucd-generate>          |
| `tools/unicode_tables`              | `unicode-bidi` 0.3.18                   | MIT OR Apache-2.0                                       | <https://github.com/servo/unicode-bidi>               |
| `tools/unicode_tables`              | `unicode-linebreak` 0.1.5               | Apache-2.0                                              | <https://github.com/axelf4/unicode-linebreak>         |
| `tools/unicode_tables`              | `unicode-properties` 0.1.5              | (MIT OR Apache-2.0) AND Unicode-3.0                     | <https://github.com/unicode-rs/unicode-properties>    |
| `tools/unicode_tables`              | `unicode-segmentation` 1.14.0           | MIT OR Apache-2.0                                       | <https://github.com/unicode-rs/unicode-segmentation>  |

The text of the shaders, in MSL, GLSL, WGSL and HLSL, and the Vulkan modules compiled
from it are mln-rs's own, under its license.

mln-rs itself has code from projects that aren't crates, and so does its port:

| Package    | From                                                                                                                   | License                                                                                      |
| ---------- | ---------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `builtins` | Mapbox's polylabel                                                                                                     | ISC, [`LICENSE-ISC-polylabel`](upstream/crates/core/builtins/LICENSE-ISC-polylabel)          |
| `builtins` | Mapbox's geojson-vt and supercluster                                                                                   | ISC, [`LICENSE-ISC-geojson-vt`](upstream/crates/core/builtins/LICENSE-ISC-geojson-vt)        |
| `builtins` | Arinko's [geo-straight-skeleton](https://github.com/Arinko-inc/geo-straight-skeleton) 0.1.1                            | MIT, [`LICENSE-MIT`](upstream/crates/core/builtins/LICENSE-MIT)                              |
| `style`    | Mapbox's geometry.hpp and feature.hpp                                                                                  | ISC, [`LICENSE-ISC`](upstream/crates/core/style/LICENSE-ISC)                                 |
| `style`    | Apple's `UnitBezier`                                                                                                   | BSD 2-Clause, in [`unitbezier.odin`](style/unitbezier.odin)                                  |
| `style`    | The [style spec](https://github.com/maplibre/maplibre-style-spec)'s `v8.json`, which its properties are generated from | BSD 3-Clause, [`LICENSE.txt`](third_party/mlt_core/licenses/maplibre-style-spec/LICENSE.txt) |

## Brotli's dictionary

`third_party/brotli_decompressor/dictionary.bin` has the words of the format's static
dictionary, appendix A of [RFC 7932](https://www.rfc-editor.org/rfc/rfc7932), which the
`brotli-decompressor` crate has under its license above.

## Unicode data

The tables of character properties in `engine/text_*_generated.odin`,
`support/unicode_tables_generated.odin`, `third_party/harfrust`,
`third_party/regex`, `third_party/unicode_bidi`,
`third_party/unicode_linebreak`, `third_party/unicode_properties` and
`third_party/unicode_segmentation` are made from the Unicode Character Database,
© Unicode, Inc., under the Unicode License v3:
[`LICENSE-Unicode`](upstream/crates/core/engine/LICENSE-Unicode).

## Fonts, images and other test data

`upstream/` is copied from mln-rs, under mln-rs's BSD 2-Clause License but for:

- The fonts in `upstream/crates/core/engine/tests/fixtures` that have a `name`
  table: Noto Sans, Noto Sans CJK, Noto Sans Khmer and Noto Mono, some of them
  subsets, under the SIL Open Font License 1.1, as each one's table says. The
  others there and those of the render tests are mln-rs's own, of simple shapes.
- The night sky images in
  [`upstream/examples/common/assets/starfield`](upstream/examples/common/assets/starfield/README.md),
  which adapt [The Milky Way panorama](https://www.eso.org/public/images/eso0932a/)
  by ESO/S. Brunier, CC BY 4.0.
- The roads in
  [`upstream/examples/common/src/app/demos/elevated_streets`](upstream/examples/common/src/app/demos/elevated_streets/README.md),
  © OpenStreetMap contributors, under the Open Database License 1.0.

mln-rs records no other terms for the tiles, sprites, styles and models there.

The desktop example's route shields draw with
[`americana-shields.woff2`](examples/common/assets/highway-shields/README.md),
which has shields and icons of OpenStreetMap Americana, CC0 1.0, and glyphs of
Noto Sans, under the
[SIL Open Font License 1.1](examples/common/assets/highway-shields/LICENSE-OFL.txt).

The fonts under `third_party/*/testdata`, which only tests read:

- `read_fonts` and `skrifa` have those of `font-test-data`, in
  [fontations](https://github.com/googlefonts/fontations) (MIT OR Apache-2.0).
  Many are subsets of published fonts, which keep their terms:
  - SIL Open Font License 1.1: Amstelvar, Cantarell, Last Resort
    High-Efficiency, M PLUS 1 Code, Noto Color Emoji, Noto Sans CJK, Noto Serif,
    Noto Serif Display, Noto Serif Hebrew, Noto Serif TC, Jacquarda Bastarda 9
    Charted and Vazirmatn.
  - Apache License 2.0: avar2 checker, Cousine, Material Icons, Material
    Symbols, Tinos and Tofu.
  - Public domain: Ahem.

  The others were made as test fonts, and neither they nor fontations name other
  terms for them.
- `read_fonts/testdata/fonts` has three subsets of Noto Sans, under the SIL Open
  Font License 1.1.
- `read_fonts/testdata/colr-01` has two COLRv1 fonts of ttf-parser, Apache
  License 2.0, [`colr_1_LICENSE`](third_party/read_fonts/testdata/colr-01/colr_1_LICENSE).
- `harfrust` has fonts of the tests and benchmarks of
  [harfrust](https://github.com/harfbuzz/harfrust) (MIT): some made for them or
  for HarfBuzz's; TradArabicTest, made from Amiri (OFL 1.1); those of Unicode's
  [text-rendering-tests](https://github.com/unicode-org/text-rendering-tests)
  (Unicode License v3; most of their `name` tables say OFL 1.1); PT Sans Caption
  (OFL 1.1,
  [`LICENSE-OFL.txt`](third_party/harfrust/licenses/PT_Sans/LICENSE-OFL.txt));
  and Roboto (Apache License 2.0).
- Those named `synth-*` and `standin-*`, and those in
  `harfrust/testdata/{corrupt,unicode-02}`, were made for this port. A few hold
  parts of the fonts above, under the same terms.

The text of the Open Font License is in
[`third_party/read_fonts/licenses/fonts/LICENSE-OFL.txt`](third_party/read_fonts/licenses/fonts/LICENSE-OFL.txt),
that of the Apache License in
[`third_party/read_fonts/LICENSE-APACHE`](third_party/read_fonts/LICENSE-APACHE).
Each font's copyright line is in its `name` table, unless subsetting removed it.

The v2 layers in `third_party/mlt_core/testdata/v2_cases.tsv` and the `spec/`
payloads in `third_party/fastpfor/testdata/interleaved.tsv` are test files of the
[MapLibre tile spec](https://github.com/maplibre/maplibre-tile-spec), MIT OR
Apache-2.0, [`LICENSE-MIT`](third_party/mlt_core/LICENSE-MIT) and
[`LICENSE-APACHE`](third_party/mlt_core/LICENSE-APACHE).

The tiles in `third_party/mlt_core/testdata/tiles` are made from the style
spec's test tiles, BSD 3-Clause,
[`LICENSE.txt`](third_party/mlt_core/licenses/maplibre-style-spec/LICENSE.txt).

## Downloaded, and not in this repository

- The style spec's tests (`mise run deps:style-spec`), with their `LICENSE.txt`.
- The benchmarks' map data (`mise run bench:fixtures`):
  [`fixtures.json`](upstream/tools/bench/fixtures.json) has each part's license
  and attribution.
- [Unity](https://github.com/ThrowTheSwitch/Unity), which the C ABI suite is
  built with, and the Unicode Character Database, which `mise run gen` reads.
