package mln_builtins

import "base:intrinsics"

// The lines' blocks.

//
// Line

// The line shader's per-drawable uniform block.
// derive(UniformBlock)
Line_Drawable_UBO :: struct #align (16) {
	// Origin and XY scale mapping the visible part to a full tile.
	tile_part:    [4]f32,
	// Rows 0 to 7 of the 16 by 16 bits of the cells that the part draws
	// (`Tile_Clip`), two to a word.
	tile_mask_0:  [4]u32,
	// Rows 8 to 15.
	tile_mask_1:  [4]u32,
	shadow_flat:  [4]f32,
	shadow_globe: [4]f32,
	ratio:        f32,

	// Interpolations
	color_t:      f32,
	blur_t:       f32,
	opacity_t:    f32,
	gapwidth_t:   f32,
	offset_t:     f32,
	width_t:      f32,
	// The rows of the tile's color ramp, under a gradient.
	ramp_height:  f32,
	row_layout:   u32,
	pad1:         f32,
	pad2:         f32,
	pad3:         f32,
}

//
// Line pattern

// The line pattern shader's per-drawable uniform block.
// derive(UniformBlock)
Line_Pattern_Drawable_UBO :: struct #align (16) {
	// Origin and XY scale mapping the visible part to a full tile.
	tile_part:      [4]f32,
	// Rows 0 to 7 of the 16 by 16 bits of the cells that the part draws
	// (`Tile_Clip`), two to a word.
	tile_mask_0:    [4]u32,
	// Rows 8 to 15.
	tile_mask_1:    [4]u32,
	shadow_flat:    [4]f32,
	shadow_globe:   [4]f32,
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
	row_layout:     u32,
	pad2:           f32,
	pad3:           f32,
}

// The line pattern shader's per-tile uniform block.
// derive(UniformBlock)
Line_Pattern_Tile_Props_UBO :: struct #align (16) {
	pattern_from: [4]f32,
	pattern_to:   [4]f32,
	// The tile's zoom ratio, the scales of the pattern that fades out and of the
	// one that fades in, and how far the crossfade is.
	scale:        [4]f32,
	texsize:      [2]f32,
	pad1:         f32,
	pad2:         f32,
}

//
// Line SDF

// The line SDF shader's per-drawable uniform block.
// derive(UniformBlock)
Line_SDF_Drawable_UBO :: struct #align (16) {
	// Origin and XY scale mapping the visible part to a full tile.
	tile_part:               [4]f32,
	// Rows 0 to 7 of the 16 by 16 bits of the cells that the part draws
	// (`Tile_Clip`), two to a word.
	tile_mask_0:             [4]u32,
	// Rows 8 to 15.
	tile_mask_1:             [4]u32,
	shadow_flat:             [4]f32,
	shadow_globe:            [4]f32,
	patternscale_a:          [2]f32,
	patternscale_b:          [2]f32,
	// A uniform pattern's center or the atlas height for per-feature patterns.
	tex_y_a_or_atlas_height: f32,
	tex_y_b:                 f32,
	ratio:                   f32,

	// Interpolations
	color_t:                 f32,
	blur_t:                  f32,
	opacity_t:               f32,
	gapwidth_t:              f32,
	offset_t:                f32,
	width_t:                 f32,
	floorwidth_t:            f32,
	row_layout:              u32,
	// The rows of the tile's color ramp, under dashes over a gradient.
	ramp_height:             f32,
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
	// A `Line_Pass`.
	line_pass:      u32,
	pad1:           f32,
	pad2:           f32,
	pad3:           f32,
}

// Shadow darkening and bias, and the frame's receiver transform.
// derive(UniformBlock)
Line_Shadow_UBO :: struct #align (16) {
	intensity:        f32,
	ground_darkening: f32,
	depth_bias:       f32,
	penumbra:         f32,
	flat_z:           [4]f32,
	row0:             [4]f32,
	row1:             [4]f32,
	row2:             [4]f32,
}

// Any line per-drawable uniform block, as large as the largest,
// `Line_SDF_Drawable_UBO`'s 144 bytes: the element of the buffer that the draws
// of a layer's programs write.
Line_Drawable_Union_UBO :: struct #align (16) {
	bytes: [144]u8,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Drawable_Union_UBO))
#assert(size_of(Line_Drawable_Union_UBO) == 9 * 16)

// Any line per-tile uniform block, as large as the largest,
// `Line_Pattern_Tile_Props_UBO`'s 64 bytes: the element of the buffer that the
// draws of a layer's programs write.
Line_Tile_Props_Union_UBO :: struct #align (16) {
	bytes: [64]u8,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Line_Tile_Props_Union_UBO))
#assert(size_of(Line_Tile_Props_Union_UBO) == 4 * 16)
