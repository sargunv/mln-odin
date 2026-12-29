# Distances and containment, as mln-rs evaluates them

`geo.jsonl` is what `port__expression__forms__distance__measures_and_contains_as_rust`
of `style` checks the forms `distance` and `within` against. Its first row
lists features: each one's kind, tile (`[z, x, y]`) and geometry in tile
coordinates. Each other row has a GeoJSON value, and for `distance` and
`within` of it the parse errors, joined, or the value or error for each
feature, in the world of Web Mercator and in that of the identity projection
(`null` is an infinite distance).

A Rust program writes it.
