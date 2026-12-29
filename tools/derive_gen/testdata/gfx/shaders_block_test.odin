#+test
#+private file
// A block declared in a test file: its derived file is `#+test`, and its group member is
// listed only in test builds.
package mln_gfx

// The reference tree's `GlobalPaintParamsUBO`.
// derive(UniformBlock)
@(private = "package")
Global_Paint_Params_UBO :: struct #align (16) {
	pattern_atlas_texsize: [2]f32,
	units_to_pixels:       [2]f32,
	world_size:            [2]f32,
	camera_to_center:      f32,
	symbol_fade_change:    f32,
	matrix_:               matrix[4, 4]f32 `debug:"matrix"`,
}

// impl(UniformBlock)
@(private = "package")
global_paint_params_ubo_block_of :: proc($T: typeid) -> ^Block where T == Global_Paint_Params_UBO {
	return &global_paint_params_ubo_block
}
