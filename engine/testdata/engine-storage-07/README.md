Golden data of the engine's tests of the MBTiles file source.

`tilejson.tsv` has a line for each archive that storage_tests_mbtiles_file_source.odin makes and
asks for its TileJSON: the case's name; the SQL values of its metadata rows, `(name, value)`, and
of its tiles' zoom levels, either of which may be empty; and `ok` with the TileJSON or `err` with
the message. The archive's URL in it is `mbtiles:///archive`.

The oracle, a Rust program, runs the text of mln-rs's `Databases::tilejson` and
`archive_tilejson` with rusqlite 0.40.2 and serde_json 1.0.157.
