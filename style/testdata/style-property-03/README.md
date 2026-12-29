# Legacy functions, as the expressions mln-rs writes for them

`functions.jsonl` is what
`port__property__function__legacy_functions_become_the_expressions_rust_writes`
of `style` checks `function_expression` against. Each row has a legacy
function, the property's type and what `function_expression` is told of the
property (`interpolated`, `convert_tokens`), then the expression it writes or
the error it reports. Of the types and `convert_tokens` that give one function
the same result, one row stands for all.

A Rust program, which compiles mln-rs's `property/function.rs`, writes it.
