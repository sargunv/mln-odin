# The expression forms, as mln-rs parses and evaluates them

`forms.jsonl` is what `port__expression__forms__parse_and_evaluate_as_rust` of
`style` checks the forms `literal`, `semiliteral`, `let`, `var`, `at`,
`in`, `index-of`, `length`, `slice`, `all`, `any`, `case`, `coalesce`,
`match`, `step`, `interpolate`, `format`, `image`, `collator` and
`number-format` against. Its first row has the feature states that the
expressions are evaluated against. Most rows have a document and the type
expected of it, then its parse errors, joined, or, of the parsed expression,
its `Debug` (which holds what it serializes to), type, dependencies and
possible outputs, and its value or error for each state, evaluated by value
and typed, at zoom 3.5 with the image `here` available (one result stands for
a list of equal ones). A document whose errors are the same whatever type is
expected has one row.

A row with a `left` and a `right` document says whether the two parse to equal
expressions. A row with a `layer` document parses it as a layer property's
expression, and has its errors or its zoom curve: the curve's kind, the stops
that cover some zoom ranges and, of an interpolation, its stops and its
factors from 0 to 4.

A Rust program writes it.
