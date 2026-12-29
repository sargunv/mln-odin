The buckets of symbol layers that Rust laid out while its render suite drew, as mln_wire writes them with no context.
layers_symbol_bucket_test.odin reads and writes them again. Between them they have every kind of size binder, camera
filters, sort keys, format section overrides, variable anchors, vertical text and icons, and icons that turn with the map.

Each file is the end of a section of a dump of the replies that the tile workers sent, from the byte where the bucket
starts, after the layer's id and values, written again in the layout that buckets have now. The Rust programs that wrote
the dump and the files are not in this tree. A section's name is the render test, the source, the tile, the reply and
the layer:

| File | Section | From |
|---|---|---|
| `0.bin` | `placement/icon-pitch-alignment/auto-rotation-alignment-map/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 291 |
| `1.bin` | `runtime/filter/pitch-after-camera-change/@r0/s2-right/2-2-2-2/1-Laid/flat.bin` | 315 |
| `2.bin` | `placement/regressions/mapbox-gl-native#11451/@r0/s1-geojson/0-0-0-0/1-Laid/a.bin` | 323 |
| `3.bin` | `placement/symbol-sort-key/placement-tile-boundary-left-then-right/@r0/s1-geojson/1-1-1-0/1-Laid/icon.bin` | 330 |
| `4.bin` | `placement/icon-size/global-state/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 334 |
| `5.bin` | `placement/text-anchor/line-collision/@r0/s2-e2w-img/2-2-2-1/1-Laid/img-e2w.bin` | 401 |
| `6.bin` | `placement/runtime-styling/layout-property-property-expression-to-zoom-expression/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 347 |
| `7.bin` | `placement/icon-size/composite-function-sdf/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 452 |
| `8.bin` | `placement/text-size/nan/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 349 |
| `9.bin` | `placement/text-size/camera-function-high-base/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 397 |
| `10.bin` | `placement/text-size/composite-expression/@r0/s1-geojson/0-0-0-0/1-Laid/reference.bin` | 390 |
| `11.bin` | `placement/text-size/composite-expression/@r0/s1-geojson/0-0-0-0/1-Laid/symbol.bin` | 466 |
| `12.bin` | `placement/text-translate/shadow-layers/@r0/s2-points/1-1-1-0/1-Laid/point-main.bin` | 366 |
| `13.bin` | `placement/text-field/formatted-vertical-font-faces/@r0/s2-point/1-1-1-1/1-Laid/point-label.bin` | 398 |
| `14.bin` | `placement/icon-text-fit/textFit-grid-short-vertical/@r0/s1-geojson/0-0-0-0/1-Laid/wh-stretch%4Fnly-stretch%4Fnly.bin` | 452 |
