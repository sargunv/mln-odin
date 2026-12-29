package mln_builtins

// The rasters' blocks.

// The raster shader's per-drawable uniform block.
// derive(UniformBlock)
Raster_Drawable_UBO :: struct #align (16) {
	// Where the tile is in the parent whose image it blends with: the
	// parent's texture coordinates of its top left corner, and its size
	// in them.
	tl_parent:    [2]f32,
	scale_parent: f32,
	// How much of the parent's image the tile shows, from 0 to 1.
	fade_t:       f32,
	// The opacity of a tile that fades in over what is under it.
	fade_opacity: f32,
	pad1:         f32,
	pad2:         f32,
	pad3:         f32,
}

// Evaluated properties that do not depend on the tile, and the quad the
// vertices' unit square (0 to 8192 on both axes) draws on.
// derive(UniformBlock)
Raster_Evaluated_Props_UBO :: struct #align (16) {
	spin_weights:      [4]f32,
	opacity:           f32,
	brightness_low:    f32,
	brightness_high:   f32,
	saturation_factor: f32,
	contrast_factor:   f32,
	pad1:              f32,
	pad2:              f32,
	pad3:              f32,
	// The quad's top left corner (x, y) and top right corner (z, w), in
	// tile units.
	coords_top:        [4]f32,
	// Its bottom left corner (x, y) and bottom right corner (z, w).
	coords_bottom:     [4]f32,
	// The perspective terms of the projective warp from the unit square
	// onto the quad (x, y), and how far it is blended towards the bilinear
	// warp (z): 0, 0, 1 for a parallelogram such as a tile's own square.
	image_warp:        [4]f32,
}
