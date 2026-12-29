# Expressions, as mln-rs parses them

`expressions.jsonl` has a row for each expression that
`port__expression__parses_and_evaluates_as_rust` of `style` parses: the
fixtures of `crates/core/style/testdata/expression_equality` (but the
`number-format` ones, which the platform's default locale formats), and each
kind of expression where each type is expected, for a layer property or not. A
row has the parse errors, joined, or, of the parsed expression, its `Debug`
(which holds what it serializes to), type, operator, dependencies, structural
hash (`DefaultHasher`), possible outputs, and its value or error at zoom 3.5
without a feature, evaluated by value and typed.

A Rust program writes it.
