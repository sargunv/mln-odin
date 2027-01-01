package mln_gfx

// The global paint parameters uniform block.
//
// Fog is disabled for an empty depth range or a ground blend of 1.
// Terrain drapes disable it until the surface samples them.
// derive(UniformBlock)
Global_Paint_Params_UBO :: struct #align (16) {
	units_to_pixels:           [2]f32,
	world_size:                [2]f32,
	camera_to_center_distance: f32,
	symbol_fade_change:        f32,
	aspect_ratio:              f32,
	pixel_ratio:               f32,
	map_zoom:                  f32,
	// Non-zero when a flat map ends at a horizon inside the view.
	shows_horizon:             i32,
	// Greatest clip w of a visible point, in camera pixels.
	far_z:                     f32,
	pad3:                      f32,
	// The fog's color: linear sRGB components through a gamma of 2.2,
	// premultiplied by its alpha, which weighs how strongly it tints.
	fog_color:                 [4]f32,
	// The color the fog turns to toward the horizon, linear and
	// premultiplied as `fog_color`.
	fog_horizon_color:         [4]f32,
	// The distances along the view, in pixels of the clip w, at which
	// the fog's depth is 0 and 1. The depth between them is a
	// perspective depth, which grows fastest near the first.
	fog_depth_range:           [2]f32,
	// Where in the fog's depth the fog starts, from 0 to 1.
	fog_ground_blend:          f32,
	// Where in the fog's depth the fog starts to turn to
	// `fog_horizon_color`, from 0 to 1.
	fog_horizon_blend:         f32,
	// The ambient light's RGB, then the flat ground's `N · L`, from 0 to 1.
	light_ambient:             [4]f32,
	// The direct light's RGB, then 0.
	light_direct:              [4]f32,
	// The direction toward the light on the unit sphere, then the
	// projection's transition from Mercator, 0, to the globe, 1.
	light_globe_dir:           [4]f32,
	// Premultiplied sRGB sky color, weighted by fog opacity.
	fog_sky_color:             [4]f32,
	// Gradient normal and horizon distance in units of the sky blend, then
	// reciprocal flat far distance (zero when disabled).
	fog_sky_gradient:          [4]f32,
}

// The per-drawable projection uniform block; see `Projection_Data`. On
// the globe, `matrix_` takes a point on the unit sphere relative to
// `anchor` to clip space, so the shaders only handle a tile's points as
// small offsets from it.
// derive(UniformBlock)
Projection_UBO :: struct #align (16) {
	matrix_:               [16]f32 `debug:"matrix"`,
	fallback_matrix:       [16]f32,
	tile_mercator_coords:  [4]f32,
	clipping_plane:        [4]f32,
	projection_transition: f32,
	depth_offset:          f32,
	// Tile-unit translation the sphere path adds; the fallback matrix
	// carries its own.
	translate:             [2]f32,
	// The tile's anchor on the unit sphere, and the clipping plane's value
	// there in W.
	anchor:                [4]f32,
	// The sine and cosine of the anchor's longitude, then of its latitude.
	anchor_angles:         [4]f32,
}
