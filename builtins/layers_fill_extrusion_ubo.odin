package mln_builtins

// The fill extrusions' blocks.

// The fill extrusion shader's per-drawable uniform block (`144` bytes).
// derive(UniformBlock)
Fill_Extrusion_Drawable_UBO :: struct #align (16) {
	pixel_coord_upper:          [2]f32,
	pixel_coord_lower:          [2]f32,
	height_factor:              f32,
	tile_ratio:                 f32,

	// Interpolations
	base_t:                     f32,
	height_t:                   f32,
	color_t:                    f32,
	opacity_t:                  f32,
	roof_height_t:              f32,
	roof_color_t:               f32,
	// The paint row layout (`rows_layout`). The high bit marks vertices with a
	// feature index, even for uniform layers sharing the same geometry.
	row_layout:                 u32,
	// How much `FillExtrusionGroundOcclusionShader` darkens the ground
	// at a wall, from 0 to 1.
	ground_occlusion_intensity: f32,
	// How far from a wall it darkens the ground: in meters, then in
	// the tile's units.
	ground_occlusion_radius:    [2]f32,
	// `[origin_u, origin_v, du_dx, du_dy]` for flat Mercator shadow projection.
	shadow_flat:                [4]f32,
	// `[origin_u, origin_v, origin_z]` for globe shadow projection.
	shadow_globe:               [3]f32,
	// The number of the bucket's vertices, for the pulled programs: a GPU may
	// run their vertex stage for an index past the last one that a draw names,
	// which must not read beyond their buffers.
	vertex_count:               u32,
	// The origin and scale that map the uncovered part to a full tile.
	tile_part:                  [4]f32,
	// Rows 0 to 7 of the 16 by 16 bits of the cells that the part draws
	// (`Tile_Clip`), two to a word.
	tile_mask_0:                [4]u32,
	// Rows 8 to 15.
	tile_mask_1:                [4]u32,
}

// The fill extrusion shader's per-tile uniform block.
// derive(UniformBlock)
Fill_Extrusion_Tile_Props_UBO :: struct #align (16) {
	pattern_from:     [4]f32,
	pattern_to:       [4]f32,
	texsize:          [2]f32,
	// The pixel ratios of the from and to images.
	pixel_ratio_from: f32,
	pixel_ratio_to:   f32,
}

// Evaluated properties that do not depend on the tile. `color`
// is the premultiplied color as r, g, b, a floats, and `roof_color` that
// of the roofs, negative where the layer has no one roof color.
// `roof_height` is negative for roofs as high as their shape's pitch
// makes them, which their vertices hold. `opacity` is what the
// draws multiply their color by, besides each extrusion's own opacity
// where it has one. `light_position` uses inward wall normals in the
// map frame. `globe_light_position` points toward the sun in the unit
// sphere's frame. The variants that darken the
// walls near the ground read how much, from 0 to 1
// (`wall_occlusion_intensity`), and over how many meters up the walls
// the darkening fades (`wall_occlusion_radius`).
// derive(UniformBlock)
Fill_Extrusion_Props_UBO :: struct #align (16) {
	color:                    [4]f32,
	// Ambient RGB scaled by its intensity, with w set to 1 for an
	// explicit override and 0 for the implicit shading model.
	ambient_light:            [4]f32,
	light_color:              [3]f32,
	wall_occlusion_intensity: f32,
	light_position:           [3]f32,
	base:                     f32,
	height:                   f32,
	light_intensity:          f32,
	vertical_gradient:        f32,
	opacity:                  f32,
	fade:                     f32,
	from_scale:               f32,
	to_scale:                 f32,
	wall_occlusion_radius:    f32,
	globe_light_position:     [3]f32,
	roof_height:              f32,
	roof_color:               [4]f32,
	// `[intensity, depth_bias, penumbra, texel_size]` when shadows are active.
	shadow_params:            [4]f32,
	// `[foreshortening, dv_dz, depth_scale, depth_offset]` for flat Mercator shadow projection.
	shadow_flat_z:            [4]f32,
	// Rows 0..2 of the globe shadow linear 3×3 transform (`w = 0`).
	shadow_globe_row0:        [4]f32,
	shadow_globe_row1:        [4]f32,
	shadow_globe_row2:        [4]f32,
}
