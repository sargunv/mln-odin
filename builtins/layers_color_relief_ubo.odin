package mln_builtins

// The color reliefs' blocks.

// The color relief shader's per-tile uniform block.
// derive(UniformBlock)
Color_Relief_Tile_Props_UBO :: struct #align (16) {
	dimension:       [2]f32, // Texture dimensions
	color_ramp_size: i32, // Number of color stops
	pad_tile0:       f32,
}

// The color relief shader's evaluated properties uniform block.
// derive(UniformBlock)
Color_Relief_Evaluated_Props_UBO :: struct #align (16) {
	opacity:      f32,
	lighting_mix: f32,
	pad_eval1:    f32,
	pad_eval2:    f32,
}
