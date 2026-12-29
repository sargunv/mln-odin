# Style JSON, as mln-rs converts it

`conversions.jsonl` is what
`port__conversion__style_json_converts_as_in_rust` of `style` checks the
converters against. A row with a `value` has what it converts to as each type,
as the style JSON of the converted value, or the converter's error. A row with
a `source` has the style JSON of the source that it makes, or the error.

A Rust program writes it.
