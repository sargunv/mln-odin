# Functions, comparisons, assertions and coercions, as mln-rs evaluates them

`functions.jsonl` is what `port__expression__functions__evaluate_as_rust` of
`style` reads. Its first row lists scenes: a feature's properties, id and
geometry type (no `properties`: no feature), its state, the global state, the
zoom and the other inputs of an evaluation. Each other row is an expression and
the type expected of it, with its parse errors, joined, or, of the parsed
expression, its `Debug` (which holds what it serializes to), type,
dependencies, and its value or error in each scene, evaluated by value and,
where that differs, typed. A null result is the one of the scene before it, and
so are the results that a list leaves out. The numbers are Rust's `Debug` of an
`f64`, other values `stringify`'s text. The collators are macOS's.

A Rust program writes it.
