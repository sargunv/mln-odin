# Sources, as mln-rs converts, serializes and edits them

`sources.txt` is a script, with a command on each line:

- `S <id>\t<source JSON>` converts a source, which the next commands change.
- `J <TileJSON>` gives the tileset source its TileJSON.
- `E <edit>\t<argument>` applies one of the edits that the source types make.
- `W` gives the source a description, and `D` compares copies of the source with
  another description or other common members with it.

`sources.golden.txt` is what `mln_style` prints for each command: the log
events, the error, or the source's `Debug` (without the number of its instance),
its style JSON and its type's options.
`port__source__convert__sources_are_as_rust_makes_them` of `style` prints
the same from the Odin code.

The oracle, the Rust program that wrote these files, is not in this tree.
