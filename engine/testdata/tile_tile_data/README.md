# Tile data as mln-rs reads, cuts and encodes it

`golden.tsv` is what `port__tile__tile_data__reads_cuts_and_encodes_as_rust` compares the Odin code with: a name, a tab, and a
value per line, in the order the test makes the cases.

| Lines | What the value is |
| --- | --- |
| `fixture <layer>`, `random <n>`, `mvt <extent> v<version>`, each also cut to `<dz>/<x>/<y>` | The number of features of the layer, and the SipHash (`DefaultHasher`) of all that they read as: type, id, encoded properties, geometry and whole polygons, and for a cut layer its uncut features and those nearby. Or the first error. |
| `clip_ring` | The SipHash of 2000 random rings clipped to a box, floats by their bits. |
| `wire <case>` | The bytes of a `TileData`'s `Wire` encoding, in hexadecimal. |

The oracle, the Rust program that wrote these files, is optimized as mln-rs ships.
