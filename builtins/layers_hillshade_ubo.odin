package mln_builtins

import "core:math"
import "mln:support"

// The hillshades' uniform and storage blocks.

// Maximum number of illumination sources supported.
MAX_ILLUMINATION_SOURCES :: 4

// The hillshade shader's per-tile uniform block, which
// `hillshade_tile_props_ubo_make` makes.
// derive(UniformBlock)
Hillshade_Tile_Props_UBO :: struct #align (16) {
	exaggeration:  f32,
	method:        i32,
	num_lights:    i32,
	// How the standard method scales a slope `s`, in radians:
	// `(exp2(curve_rate * s) - 1) * curve_scale`, or `s` itself where
	// `curve_rate` is 0.
	curve_rate:    f32,
	curve_scale:   f32,
	lighting_mix:  f32,
	// Vertical midpoint curvature of `log2(stretch)` along east and north
	// (`center - corner_avg`), weighted by `4 * row_t * (1 - row_t)`.
	scale_curve:   [2]f32,
	// The ground's frame at the tile's top left, top right, bottom left
	// and bottom right corners, `[north x, north y, log2_east_stretch,
	// log2_north_stretch]`.
	ground_frames: [4][4]f32,
}

// The block of a tile whose ground has `frame` at its corners and center,
// of a hillshade of `exaggeration`, shaded by `method` with `num_lights`
// lights.
@(private, require_results)
hillshade_tile_props_ubo_make :: proc(
	frame: Hillshade_Ground_Frame,
	exaggeration: f32,
	method: i32,
	num_lights: i32,
	lighting_mix: f32,
) -> Hillshade_Tile_Props_UBO {
	curve_rate, curve_scale := standard_slope_curve(exaggeration)
	return {
		exaggeration = exaggeration,
		method = method,
		num_lights = num_lights,
		curve_rate = curve_rate,
		curve_scale = curve_scale,
		lighting_mix = lighting_mix,
		scale_curve = frame.scale_curve,
		ground_frames = frame.corners,
	}
}

// The standard method's `curve_rate` and `curve_scale` for `exaggeration`,
// which scale a slope `s` from 0 to π/2 exponentially to
// `(b^s - 1) / (b^(π/2) - 1) * π/2`, of the base `b = 1.875 - 1.75 *
// exaggeration`.
@(private = "file", require_results)
standard_slope_curve :: proc(exaggeration: f32) -> (curve_rate: f32, curve_scale: f32) {
	MAX_SLOPE :: f64(math.PI / 2)
	base := 1.875 - 1.75 * f64(support.clamp_nan(exaggeration, 0.0, 1.0))
	ln_base := support.ln(base)
	if math.is_nan(ln_base) || abs(ln_base) < 1e-3 {
		return 0.0, 0.0
	}
	return f32(support.log2(base)), f32(MAX_SLOPE / support.expm1(ln_base * MAX_SLOPE))
}

// Evaluated properties that do not depend on the tile. The
// colors are the premultiplied `mln_style.Color` as r, g, b, a floats.
// derive(UniformBlock)
Hillshade_Evaluated_Props_UBO :: struct #align (16) {
	accent:     [4]f32,
	// The light directions, one for each light source: `[sin(az) * cos(alt),
	// -cos(az) * cos(alt), sin(alt), az]`.
	light_dirs: [MAX_ILLUMINATION_SOURCES][4]f32,
	shadows:    [MAX_ILLUMINATION_SOURCES][4]f32,
	highlights: [MAX_ILLUMINATION_SOURCES][4]f32,
}

// The hillshade prepare shader's per-drawable uniform block.
// derive(UniformBlock)
Hillshade_Prepare_Drawable_UBO :: struct #align (16) {
	matrix_: [16]f32 `debug:"matrix"`,
}

// The hillshade prepare shader's per-tile uniform block.
// derive(UniformBlock)
Hillshade_Prepare_Tile_Props_UBO :: struct #align (16) {
	// How the DEM's texels decode, as `mln_engine.Dem_Unpack` does:
	// the weights of a texel's red, green and blue channels, from 0 to 255,
	// then the base added to their sum.
	unpack:           [4]f32,
	dimension:        [2]f32,
	zoom:             f32,
	// What the sum is multiplied by, to meters.
	unpack_scale:     f32,
	// The log2 of the zoom 0 world's width in meters, which with the
	// zoom gives the meters a DEM pixel spans.
	log2_world_width: f32,
	pad1:             f32,
	pad2:             f32,
	pad3:             f32,
}
