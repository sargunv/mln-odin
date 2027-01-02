package mln_builtins

// The symbols' blocks.

// The symbol shader's per-drawable uniform block.
// derive(UniformBlock)
Symbol_Drawable_UBO :: struct #align (16) {
	label_plane_matrix: [16]f32,
	coord_matrix:       [16]f32,
	texsize:            [2]f32,
	texsize_icon:       [2]f32,
	is_text_prop:       i32,
	rotate_symbol:      i32,
	pitch_with_map:     i32,
	// Zero for uniform sizes, one for source sizes and two for zoom pairs.
	size_stops:         i32,
	row_layout:         u32,
	is_offset:          i32,
	size_t:             f32,
	size:               f32,
	// Interpolations
	fill_color_t:       f32,
	halo_color_t:       f32,
	opacity_t:          f32,
	halo_width_t:       f32,
	halo_blur_t:        f32,
	is_along_line:      i32,
	// 0 for a label at its anchor, 1 for one at a variable anchor whose position
	// placement projected, and 2 for one that the shader projects, whose
	// `projected_pos.xy` is the shift from its anchor per em.
	is_variable_anchor: i32,
	pitched_scale:      f32,
	translation:        [2]f32,
	gamma_scale:        f32,
	// Whether the draw's first instance draws the halos, before the
	// next draws the fills.
	draws_halo:         i32,
	// The rows of the palette's colors: see `symbol_text_binders_palette_layout`.
	palette_layout:     u32,
	palette_1_t:        f32,
	palette_2_t:        f32,
	palette_3_t:        f32,
}

// The symbol shader's evaluated properties uniform block. The colors are
// premultiplied r, g, b, a floats.
// derive(UniformBlock)
Symbol_Evaluated_Props_UBO :: struct #align (16) {
	text_fill_color: [4]f32,
	text_halo_color: [4]f32,
	text_opacity:    f32,
	text_halo_width: f32,
	text_halo_blur:  f32,
	lighting_mix:    f32,
	icon_fill_color: [4]f32,
	icon_halo_color: [4]f32,
	icon_opacity:    f32,
	icon_halo_width: f32,
	icon_halo_blur:  f32,
	pad2:            f32,
	// Premultiplied in linear light, as a glyph's layers are composited.
	palette_1:       [4]f32,
	palette_2:       [4]f32,
	palette_3:       [4]f32,
}
