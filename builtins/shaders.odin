package mln_builtins

// The built-in layer types' programs (`programs`), and every program a map
// of the built-ins draws with: those and the engine's (`map_programs`). This
// file has what the layer types' programs share; shaders_2.odin has the rest.

import mln_gfx "mln:gfx"

// Where a vertex samples the program's textures, in their texels.
@(private)
TEXTURE_POS :: mln_gfx.Attribute {
	name     = "texture_pos",
	format   = .Short2,
	variants = mln_gfx.Variants_All{},
}

// The image a program's fragment stage samples.
@(private)
IMAGE :: mln_gfx.Program_Texture {
	name     = "image",
	read     = .Filtered,
	stages   = .Fragment,
	variants = mln_gfx.Variants_All{},
}
