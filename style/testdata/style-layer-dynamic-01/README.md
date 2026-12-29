# What a dynamic layer's values print

`debug.txt` has a layer of the dynamic type `test:print` on each line: a layout
property, a paint property and a map of each kind. `debug.golden.txt` is Rust's
`Debug` of each `DynamicLayerStyle`, then of its paint without a transition,
evaluated, and in transition from the last layer's, without a clock and with one
at 5 s, before and after an evaluation 250 ms later; last, of two values that
fade. `port__layer_dynamic__values_print_as_rust_prints_them` of `style`
compares the same from the Odin code with it.

The oracle, the Rust program that wrote these files, is not in this tree.
