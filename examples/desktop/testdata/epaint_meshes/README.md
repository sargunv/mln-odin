# epaint goldens

`epaint_meshes.txt` is what epaint 0.37.0, egui's tessellator, makes of shapes
such as the controls paint, for `port__overlay__meshes_are_epaints` of
`overlay_test.odin`. A shape has three lines: the pixels per point and the
shape, its vertices (position in points and premultiplied color, as hex), and
its indices.

Written by a Rust program.
