package mln_builtins

// The color reliefs' blocks.

// Maximum number of ramp stops stored directly in
// `Color_Relief_Evaluated_Props_UBO`.
@(private)
UBO_MAX_STOPS :: 64

// The vectors that hold `UBO_MAX_STOPS` elevations.
@(private)
UBO_ELEVATION_VECTORS :: UBO_MAX_STOPS / 4

// Ramp lookup modes stored in `Color_Relief_Evaluated_Props_UBO.ramp_mode`.

// The stops are in the block.
@(private)
RAMP_MODE_UBO :: u32(0)
// The stops' colors are in a texture, and their elevations a uniform grid.
@(private)
RAMP_MODE_UNIFORM_TEXTURE :: u32(1)
// The stops' colors and elevations are in textures.
@(private)
RAMP_MODE_TEXTURE_SEARCH :: u32(2)

// The color relief shader's per-tile uniform block.
// derive(UniformBlock)
Color_Relief_Tile_Props_UBO :: struct #align (16) {
	dimension: [2]f32, // Texture dimensions
	pad_tile0: f32,
	pad_tile1: f32,
}

// The color relief shader's evaluated properties uniform block.
// derive(UniformBlock)
Color_Relief_Evaluated_Props_UBO :: struct #align (16) {
	opacity:       f32,
	// Lookup mode: 0 = inline UBO stops, 1 = uniform-grid color texture,
	// 2 = binary-searched elevation and color textures.
	ramp_mode:     u32,
	stop_count:    u32,
	min_elevation: f32,
	inv_step:      f32,
	lighting_mix:  f32,
	pad_eval1:     f32,
	pad_eval2:     f32,
	// Stop elevations packed 4 per vec4 (`i / 4`, component `i % 4`),
	// read in mode 0.
	elevations:    [UBO_ELEVATION_VECTORS][4]f32,
	// Premultiplied RGBA stop colors, read in mode 0.
	colors:        [UBO_MAX_STOPS][4]f32,
}
