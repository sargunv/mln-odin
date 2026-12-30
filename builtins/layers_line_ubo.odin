package mln_builtins

import "base:intrinsics"

// The lines' blocks.

//
// Line

// The line shader's per-drawable uniform block.
// derive(UniformBlock)
Line_Drawable_UBO :: struct #align (16) {
	// Origin and XY scale mapping the visible part to a full tile.
	tile_part:   [4]f32,
	ratio:       f32,

	// Interpolations
	color_t:     f32,
	blur_t:      f32,
	opacity_t:   f32,
	gapwidth_t:  f32,
	offset_t:    f32,
	width_t:     f32,
	// The rows of the tile's color ramp, under a gradient.
	ramp_height: f32,
}

//
// Line pattern

// The line pattern shader's per-drawable uniform block.
// derive(UniformBlock)
Line_Pattern_Drawable_UBO :: struct #align (16) {
	// Origin and XY scale mapping the visible part to a full tile.
	tile_part:      [4]f32,
	ratio:          f32,

	// Interpolations
	blur_t:         f32,
	opacity_t:      f32,
	gapwidth_t:     f32,
	offset_t:       f32,
	width_t:        f32,
	pattern_from_t: f32,
	pattern_to_t:   f32,
	floorwidth_t:   f32,
	pad1:           f32,
	pad2:           f32,
	pad3:           f32,
}

// The line pattern shader's per-tile uniform block.
// derive(UniformBlock)
Line_Pattern_Tile_Props_UBO :: struct #align (16) {
	pattern_from: [4]f32,
	pattern_to:   [4]f32,
	scale:        [4]f32,
	texsize:      [2]f32,
	fade:         f32,
	pad1:         f32,
}

//
// Line SDF

// The line SDF shader's per-drawable uniform block.
// derive(UniformBlock)
Line_SDF_Drawable_UBO :: struct #align (16) {
	// Origin and XY scale mapping the visible part to a full tile.
	tile_part:      [4]f32,
	patternscale_a: [2]f32,
	patternscale_b: [2]f32,
	tex_y_a:        f32,
	tex_y_b:        f32,
	ratio:          f32,

	// Interpolations
	color_t:        f32,
	blur_t:         f32,
	opacity_t:      f32,
	gapwidth_t:     f32,
	offset_t:       f32,
	width_t:        f32,
	floorwidth_t:   f32,
	// The height of the bucket's dash atlas, where the dash array differs
	// by feature: the shaders then read the patterns from an attribute.
	atlas_height:   f32,
	// The rows of the tile's color ramp, under dashes over a gradient.
	ramp_height:    f32,
}

// The line SDF shader's per-tile uniform block.
// derive(UniformBlock)
Line_SDF_Tile_Props_UBO :: struct #align (16) {
	sdfgamma: f32,
	mix:      f32,
	pad1:     f32,
	pad2:     f32,
}

// Evaluated properties that do not depend on the tile.
// derive(UniformBlock)
Line_Evaluated_Props_UBO :: struct #align (16) {
	color:          [4]f32,
	blur:           f32,
	opacity:        f32,
	gapwidth:       f32,
	offset:         f32,
	width:          f32,
	floorwidth:     f32,
	lighting_mix:   f32,
	raised_opacity: f32,
	depth_only:     u32,
	pad1:           f32,
	pad2:           f32,
	pad3:           f32,
}

// Any line per-drawable uniform block, as large as the largest,
// `Line_SDF_Drawable_UBO`'s 80 bytes: the element of the buffer that the draws
// of a layer's programs write.
Line_Drawable_Union_UBO :: struct #align (16) {
	bytes: [80]u8,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Drawable_Union_UBO))
#assert(size_of(Line_Drawable_Union_UBO) == 5 * 16)

// Any line per-tile uniform block, as large as the largest,
// `Line_Pattern_Tile_Props_UBO`'s 64 bytes: the element of the buffer that the
// draws of a layer's programs write.
Line_Tile_Props_Union_UBO :: struct #align (16) {
	bytes: [64]u8,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Tile_Props_Union_UBO))
#assert(size_of(Line_Tile_Props_Union_UBO) == 4 * 16)
