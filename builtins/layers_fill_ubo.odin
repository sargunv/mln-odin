package mln_builtins

import "base:intrinsics"

// The fills' blocks.

// The fill shader's per-draw uniform block.
// derive(UniformBlock)
Fill_Drawable_UBO :: struct #align (16) {
	// Interpolations
	color_t:         f32,
	opacity_t:       f32,
	// How far from each corner, in tile units, its arc meets its
	// edges, before each vertex's own limit (`Fill_Arc_Vertex`).
	corner_distance: f32,
	pad2:            f32,
}

// The fill outline shader's per-draw uniform block.
// derive(UniformBlock)
Fill_Outline_Drawable_UBO :: struct #align (16) {
	// Interpolations
	outline_color_t: f32,
	opacity_t:       f32,
	// Where `FillOutlinePulledShader` finds a vertex's paint values in the
	// buffer it reads them from, in words, a byte each from the lowest:
	// how many a vertex takes, then the offset in them of its outline
	// color and its opacity.
	paint_layout:    u32,
	// How far from each corner, in tile units, its arc meets its
	// edges, before each vertex's own limit (`Fill_Arc_Vertex`).
	corner_distance: f32,
}

// The fill pattern shader's per-draw uniform block.
// derive(UniformBlock)
Fill_Pattern_Drawable_UBO :: struct #align (16) {
	pixel_coord_upper: [2]f32,
	pixel_coord_lower: [2]f32,
	tile_ratio:        f32,

	// Interpolations
	pattern_from_t:    f32,
	pattern_to_t:      f32,
	opacity_t:         f32,
	color_t:           f32,
	// How far from each corner, in tile units, its arc meets its
	// edges, before each vertex's own limit (`Fill_Arc_Vertex`).
	corner_distance:   f32,
	pad2:              f32,
	pad3:              f32,
}

// The fill pattern shader's per-tile uniform block.
// derive(UniformBlock)
Fill_Pattern_Tile_Props_UBO :: struct #align (16) {
	pattern_from:     [4]f32,
	pattern_to:       [4]f32,
	texsize:          [2]f32,
	sdf:              f32,
	// The pixel ratios of the from and to images.
	pixel_ratio_from: f32,
	pixel_ratio_to:   f32,
	pad1:             f32,
	pad2:             f32,
	pad3:             f32,
}

// Evaluated properties that do not depend on the tile.
// derive(UniformBlock)
Fill_Evaluated_Props_UBO :: struct #align (16) {
	color:         [4]f32,
	outline_color: [4]f32,
	opacity:       f32,
	fade:          f32,
	from_scale:    f32,
	to_scale:      f32,
	lighting_mix:  f32,
	pad0:          f32,
	pad1:          f32,
	pad2:          f32,
}

// Any fill per-draw uniform block, as large as the largest, 48 bytes: the
// element of the buffer that the draws of a layer's programs write.
Fill_Drawable_Union_UBO :: struct #align (16) {
	bytes: [48]u8,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Drawable_Union_UBO))
#assert(size_of(Fill_Drawable_Union_UBO) == 3 * 16)

// Any fill per-tile uniform block, 48 bytes: the element of the buffer
// that the draws of a layer's programs write.
Fill_Tile_Props_Union_UBO :: struct #align (16) {
	fill_pattern_tile_props_ubo: Fill_Pattern_Tile_Props_UBO,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Fill_Tile_Props_Union_UBO))
#assert(size_of(Fill_Tile_Props_Union_UBO) == 4 * 16)
