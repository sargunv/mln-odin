`values.txt` is what mln-rs makes of the values that `golden_values` in
`expression_value_test.odin` builds, in order. A blank line ends each value,
whose lines are: its type's name, the hash of its type, `stringify`, its
`{:?}`, `hash_value`'s hash, the JSON of `to_feature_value` and the `{:?}` of
`from_feature_value` of that.

A Rust program writes it.
