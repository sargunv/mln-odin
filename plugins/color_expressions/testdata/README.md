# color_expressions goldens

`evaluate.txt` holds what `mln_color_expressions`' plugins return, one call per
line: `<mix|contrast> <overload> <arguments> = <color>` or
`... ! <error text>`. A color is the hex bits of its four `f32` channels, the
factor of `mix` the hex bits of an `f64`; NaNs match any NaN. The cases are the
edges of each argument, random colors, and the adjacent floats between which
`contrast-color` changes its choice.

Written by a Rust program.
