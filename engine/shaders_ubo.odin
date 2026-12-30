package mln_engine

// The blocks of the sky, the atmosphere, the layer composite and the video
// frame.

// The sky properties uniform block. The colors are premultiplied
// r, g, b, a floats.
// derive(UniformBlock)
Sky_Props_UBO :: struct #align (16) {
	sky_color:           [4]f32,
	horizon_color:       [4]f32,
	horizon:             [2]f32,
	horizon_normal:      [2]f32,
	viewport_size:       [2]f32,
	sky_horizon_blend:   f32,
	// How far the view has turned to the globe: 0 draws the flat
	// horizon, 1 the globe's.
	sky_blend:           f32,
	// From clip space to unit-sphere space around the camera, whose
	// points are the directions of the view's rays.
	inv_view_projection: [16]f32,
	// The planet's center from the camera, in its radii.
	globe_center:        [4]f32,
	// The logical pixels that a radian takes at the center of the view.
	pixels_per_radian:   f32,
	pixel_ratio:         f32,
	// The `atmosphere-blend` that shows, which the sky fades out under.
	atmosphere_blend:    f32,
	pad0:                f32,
}

// The atmosphere properties uniform block.
// derive(UniformBlock)
Atmosphere_Props_UBO :: struct #align (16) {
	inv_view_projection: [16]f32,
	camera_position:     [4]f32,
	// Unit sun direction on the unit sphere; `.w` holds the interior atmosphere blend.
	sun_position:        [4]f32,
	// Premultiplied soft halo color scaled by altitude and projection fade.
	halo_color:          [4]f32,
	// `.x` holds the Rayleigh rim blend; `.y` holds the outer halo extent in planet radii.
	rim_params:          [4]f32,
}

// The layer composite shader's uniform block: the opacity the
// layer's texture is composited with, and the blend the shader computes
// against the backdrop texture.
// derive(UniformBlock)
Layer_Composite_UBO :: struct #align (16) {
	opacity: f32,
	// One of the `Layer_Composite_Blend_Mode` values.
	blend:   i32,
	pad2:    f32,
	pad3:    f32,
}

// How the layer composite shader blends the texture with the backdrop.
// derive(Debug)
Layer_Composite_Blend_Mode :: enum i32 {
	// The texture is drawn as it is, for the pipeline's blend to composite.
	None        = 0,
	// The shader composites the texture over the backdrop with these blend modes
	// of the W3C compositing spec, which no blend function expresses.
	Multiply    = 1,
	Overlay     = 2,
	Color       = 3,
	Luminosity  = 4,
	Hard_Light  = 5,
	Difference  = 6,
	Exclusion   = 7,
	Darken      = 8,
	Lighten     = 9,
	Soft_Light  = 10,
	Color_Dodge = 11,
	Color_Burn  = 12,
	Hue         = 13,
	Saturation  = 14,
}

// The video frame shader's uniform block: the rows of the matrix that
// turns a YUV sample `(y, u, v, 1)` into straight RGB, and the size in
// texels of the texture it draws into.
// derive(UniformBlock)
Video_Frame_Props_UBO :: struct #align (16) {
	to_rgb: [3][4]f32,
	size:   [2]f32,
	pad0:   f32,
	pad1:   f32,
}
