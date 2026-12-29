# Layers, as mln-rs makes, changes, compares and evaluates them

`layers.txt` and `dynamic.txt` are scripts, with a command on each line:

- `L <layer JSON>` converts a layer; `X` does with experimental style features
  enabled.
- `S <name>\t<paint, layout or ->\t<JSON>` sets a property of the last layer.
- `V <global state JSON>` reevaluates its visibility.

`layers.golden.txt` and `dynamic.golden.txt` are what `mln_style` prints for
each command: the log events, or the error, or the layer: its style JSON, what
its tiles lay out by, its wire bytes, whether going from each earlier layer to
it and back lays tiles out again (1, 2, or 3 for both), and its paint, evaluated
for a frame. `layers.txt` has layers of the built-in types; `dynamic.txt` ones of
four dynamic types with properties of every kind, whose paint is also evaluated
while it is in transition from the last layer's. `["test:host"]` is a number
that only the host knows. `port__layer__type___layers_are_as_rust_makes_them` and
`port__layer__type___dynamic_layers_are_as_rust_makes_them` of `style`
print the same from the Odin code.

The oracle, the Rust program that wrote these files, is not in this tree.

`debug.txt` has one layer or more of each built-in type (`L`), with values of
every type that a layer property has; `F` fills what the last layer's filter
finds on first use. `debug.golden.txt` is Rust's `Debug` of each `LayerStyle`,
which `port__layer__type___style_data_prints_as_rust_prints_it` compares with
the Odin code's.
