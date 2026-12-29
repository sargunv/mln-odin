# What the symbol placement shows

`buckets.bin` holds buckets of symbol layers, each after its length as a little-endian `u32`, as mln_wire writes them with
no context: those that Rust laid out while its render suite drew, and changed copies that make a part wait for the other,
an icon fitted to a text with variable anchors collide, or a label run along a steep line. `placement.txt` has a line for
each frame of the test `port__layers__symbol__placement__shows_what_rust_shows`: its scenario, bucket and name, whether
buckets were added and changed, how many shapes it tested and symbols it recorded, how many symbols it placed, texts and
icons shown, variable offsets and orientations it holds, and the FNV-1a hash of all it shows, down to each vertex's
opacity and position, as Rust's participant shows it.

The Rust program that wrote these files is not in this tree. Each bucket is the end of a section of a dump of the
replies that the tile workers sent, from the byte where the bucket starts, written again in the layout that buckets have
now. A section's name is the render test, the source, the tile, the reply and the layer:

| Section | From | Symbols |
|---|---|---|
| `placement/icon-text-fit/textFit-grid-short-vertical/@r0/s1-geojson/0-0-0-0/1-Laid/wh-stretch%4Fr%53hrink-stretch%4Fr%53hrink.bin` | 466 | 1 |
| `placement/combinations/symbol-translucent--raster-translucent/@r0/s1-geojson/11-11-379-804/1-Laid/symbol-translucent.bin` | 331 | 1 |
| `placement/symbol-placement/line-center-upperright/@r0/s1-maplibre/16-16-35210-21499/1-Laid/line-center.bin` | 334 | 11 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin` | 421 | 3 |
| `placement/text-writing-mode/point_label/cjk-variable-anchors-vertical-horizontal-mode/@r0/s1-point/0-0-0-0/1-Laid/text.bin` | 362 | 4 |
| `placement/text-keep-upright/line-placement-true-offset/@r0/s1-geojson/0-0-0-0/1-Laid/text.bin` | 343 | 13 |
| `placement/projection/globe/text-always-overlap-occluded/point-variable-anchor/@r0/s1-geojson/1-1-1-1/1-Laid/text.bin` | 346 | 9 |
| `placement/text-pitch-alignment/map-text-rotation-alignment-viewport/@r0/s1-maplibre/16-16-35210-21499/1-Laid/text.bin` | 368 | 29 |
| `placement/text-keep-upright/line-placement-false/@r0/s1-maplibre/14-14-8802-5374/1-Laid/line-placement-false.bin` | 419 | 14 |
| `static/filter/distance-from-camera/@r0/s1-points/2-2-2-2/1-Laid/symbols.bin` | 378 | 3 |
| `static/filter/distance-from-camera-feature/@r0/s1-line/2-2-2-1/1-Laid/symbols.bin` | 357 | 3 |
| `placement/text-overlap/cooperative/@r0/s1-geojson/0-0-0-0/1-Laid/symbol%41.bin` | 380 | 3 |
| `placement/icon-overlap/cooperative/@r0/s1-geojson/0-0-0-0/1-Laid/symbol%41.bin` | 351 | 3 |
| `placement/symbol-z-order/pitched/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin` | 325 | 3 |
| `placement/font-faces/vertical-alternates/@r0/s1-horizontal/1-1-1-0/1-Laid/horizontal.bin` | 350 | 3 |
| `static/filter/pitch-feature/@r0/s1-points/2-2-1-2/1-Laid/symbols.bin` | 400 | 2 |
| `placement/symbol-sort-key/placement-tile-boundary-left-then-right/@r0/s1-geojson/1-1-0-0/1-Laid/icon.bin` | 330 | 2 |
| `placement/symbol-sort-key/constant-tile-boundary/@r0/s1-geojson/1-1-1-0/1-Laid/icon.bin` | 447 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 349 | 2 |
| `static/filter/bearing/@r0/s2-south/2-2-2-2/1-Laid/north-up.bin` | 325 | 1 |
| `placement/text-writing-mode/point_label/cjk-variable-anchors-vertical-mode/@r0/s1-point/0-0-0-0/1-Laid/text.bin` | 360 | 3 |
| `placement/text-writing-mode/point_label/cjk-horizontal-vertical-mode/@r0/s1-point/0-0-0-0/1-Laid/text.bin` | 353 | 3 |
| `placement/regressions/mapbox-gl-native#11729/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 350 | 2 |
| `placement/icon-text-fit/width-text-anchor-padding/@r0/s1-geojson/0-0-0-0/1-Laid/anchor-bottom-right.bin` | 463 | 1 |
| `placement/icon-text-fit/height-text-anchor-padding/@r0/s1-geojson/0-0-0-0/1-Laid/anchor-bottom-right.bin` | 463 | 1 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, `icon-optional` | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, with one part of each symbol | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, `text-optional` | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, with one part of each symbol | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, neither optional | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, with one part of each symbol | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, `icon-optional` | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, with one part of each symbol | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, `text-optional` | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, with one part of each symbol | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, neither optional | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, with one part of each symbol | 421 | 3 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, with the parts' overlap `never` | 381 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, with a part of the icon alone | 381 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, the same, `icon-overlap: always` | 381 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, with a part of the icon alone | 381 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, the same, `icon-text-fit: none` | 381 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, with a part of the icon alone | 381 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, `text-overlap: always` | 381 | 2 |
| `placement/icon-text-fit/both-collision-variable-anchor-text-fit/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin`, with an icon alone where the text goes | 381 | 2 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, `text-overlap: always`, `icon-optional` | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, `icon-overlap: always`, `text-optional` | 421 | 3 |
| `placement/symbol-z-order/viewport-y/@r0/s1-icon-source/0-0-0-0/1-Laid/icons.bin`, with its icons' triangles in both alignments, sorted by y | 421 | 3 |
| `placement/text-writing-mode/line_label/mixed/@r0/s1-maplibre/2-2-1-2/1-Laid/lines-symbol.bin`, with its circles along its glyphs' path | 335 | 3 |
| `placement/text-writing-mode/line_label/chinese/@r0/s1-maplibre/2-2-1-2/1-Laid/lines-symbol.bin`, with its circles along its glyphs' path | 335 | 2 |
| `placement/text-writing-mode/line_label/mixed-upright-digits/@r0/s1-maplibre/3-3-4-4/1-Laid/lines-symbol.bin`, with its circles along its glyphs' path | 340 | 5 |
| `placement/text-writing-mode/line_label/mixed-upright-edge-cases/@r0/s1-maplibre/2-2-1-1/1-Laid/lines-symbol.bin`, with its circles along its glyphs' path | 335 | 4 |
| `placement/text-writing-mode/line_label/mixed/@r0/s1-maplibre/2-2-1-2/1-Laid/lines-symbol.bin`, with variable anchors | 335 | 3 |
| `placement/icon-overlap/default/@r0/s1-geojson/0-0-0-0/1-Laid/symbol%42.bin`, with its SDF icons' triangles in both alignments, sorted by y | 350 | 2 |
