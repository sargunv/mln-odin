# A style's roots, as mln-rs converts them

`roots.jsonl` is what `port__projection__style_roots_convert_as_in_rust` of
`style` checks a style's `projection`, `light`, `sky` and `terrain`
against. A row has the style JSON of one, and its conversion error or its
value: of a projection, its plain name, whether tiles stay flat and its
definition at some zooms; of a light and a sky, their properties evaluated at
zoom 5, and a light's ambient override; of a terrain, its source and
exaggeration. An `f32` is written as Rust displays it.

A Rust program writes it.
