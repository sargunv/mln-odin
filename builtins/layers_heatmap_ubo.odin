package mln_builtins

// The heatmaps' blocks, and the heatmap texture's.

// The heatmap shader's per-drawable uniform block.
// derive(UniformBlock)
Heatmap_Drawable_UBO :: struct #align (16) {
	extrude_scale:       f32,

	// Interpolations
	weight_t:            f32,
	radius_t:            f32,
	globe_extrude_scale: f32,
}

// Evaluated properties that do not depend on the tile.
// derive(UniformBlock)
Heatmap_Evaluated_Props_UBO :: struct #align (16) {
	weight:        f32,
	radius:        f32,
	intensity:     f32,
	density_range: f32,
}

// The heatmap texture shader's properties uniform block.
// derive(UniformBlock)
Heatmap_Texture_Props_UBO :: struct #align (16) {
	globe_rays:      [16]f32,
	globe_camera:    [4]f32,
	inv_w_slope:     [2]f32,
	inv_w_intercept: f32,
	opacity:         f32,
	density_range:   f32,
	lighting_mix:    f32,
	// Density texture dimensions for cubic reconstruction, or zero for bilinear.
	cubic_size:      [2]f32,
}
