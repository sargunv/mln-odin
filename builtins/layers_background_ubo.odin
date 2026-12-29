package mln_builtins

// The backgrounds' blocks.

// Evaluated properties that do not depend on the tile.
// `color` is the premultiplied color as r, g, b, a floats.
// derive(UniformBlock)
Background_Props_UBO :: struct #align (16) {
	color:        [4]f32,
	opacity:      f32,
	lighting_mix: f32,
	pad2:         f32,
	pad3:         f32,
}

// The background pattern shader's per-drawable uniform block.
// derive(UniformBlock)
Background_Pattern_Drawable_UBO :: struct #align (16) {
	pixel_coord_upper:    [2]f32,
	pixel_coord_lower:    [2]f32,
	tile_units_to_pixels: f32,
	pad1:                 f32,
	pad2:                 f32,
	pad3:                 f32,
}

// Evaluated properties that do not depend on the tile.
// derive(UniformBlock)
Background_Pattern_Props_UBO :: struct #align (16) {
	pattern_tl_a:   [2]f32,
	pattern_br_a:   [2]f32,
	pattern_tl_b:   [2]f32,
	pattern_br_b:   [2]f32,
	pattern_size_a: [2]f32,
	pattern_size_b: [2]f32,
	scale_a:        f32,
	scale_b:        f32,
	mix:            f32,
	opacity:        f32,
	// The size of the layer's pattern atlas, in texels.
	texsize:        [2]f32,
	lighting_mix:   f32,
	pad2:           f32,
}
