package mln_builtins

// The circles' blocks.

// The circle shader's per-drawable uniform block.
// derive(UniformBlock)
Circle_Drawable_UBO :: struct #align (16) {
	extrude_scale:       [2]f32,

	// Interpolations
	color_t:             f32,
	radius_t:            f32,
	blur_t:              f32,
	opacity_t:           f32,
	stroke_color_t:      f32,
	stroke_width_t:      f32,
	stroke_opacity_t:    f32,
	globe_extrude_scale: f32,
	// Stride in texels and offsets in scalar fields of one or two floats, four
	// bits each.
	row_layout:          u32,
	pad3:                f32,
}

// Evaluated properties that do not depend on the tile. The
// colors are premultiplied, as r, g, b, a floats.
// derive(UniformBlock)
Circle_Evaluated_Props_UBO :: struct #align (16) {
	color:          [4]f32,
	stroke_color:   [4]f32,
	radius:         f32,
	blur:           f32,
	opacity:        f32,
	stroke_width:   f32,
	stroke_opacity: f32,
	scale_with_map: i32,
	pitch_with_map: i32,
	lighting_mix:   f32,
}
