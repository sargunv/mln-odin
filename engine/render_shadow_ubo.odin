package mln_engine

// Uniform blocks for engine-drawn ground shadow passes.

// Per-draw compact affine shadow receiver coordinates (`32` bytes) for
// `programs_ground_shadow`.
// derive(UniformBlock)
@(private)
Ground_Shadow_Drawable_UBO :: struct #align (16) {
	// `{origin_u, origin_v, du_dx, du_dy}` for flat Mercator tile coordinates.
	shadow_flat:  [4]f32,
	// `{origin_u, origin_v, origin_z, 0.0}` for globe anchor-relative offsets.
	shadow_globe: [4]f32,
}

// Shared per-frame parameters for `programs_ground_shadow`.
// derive(UniformBlock)
@(private)
Ground_Shadow_Props_UBO :: struct #align (16) {
	// `{ground_darkening_r, ground_darkening_g, ground_darkening_b, depth_bias}`.
	shadow_params:     [4]f32,
	// `{penumbra, 0.0, 0.0, 0.0}`.
	shadow_filter:     [4]f32,
	// `{foreshortening, dv_dz, depth_scale, depth_offset}` for flat Mercator elevation terms.
	shadow_flat_z:     [4]f32,
	// Rows 0..2 of the globe shadow linear 3×3 transform (`w = 0`).
	shadow_globe_row0: [4]f32,
	shadow_globe_row1: [4]f32,
	shadow_globe_row2: [4]f32,
}
