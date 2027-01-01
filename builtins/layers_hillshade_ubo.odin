package mln_builtins

import "core:math"
import "mln:support"

// The hillshades' uniform and storage blocks.

// Maximum number of illumination sources supported.
MAX_ILLUMINATION_SOURCES :: 4

// What of the hillshade shader's values varies by tile.
// derive(UniformBlock)
Hillshade_Tile_Props_UBO :: struct #align (16) {
	// The ground's frame at the tile's top left, top right, bottom left
	// and bottom right corners, `[north x, north y, log2_east_stretch,
	// log2_north_stretch]`.
	ground_frames: [4][4]f32,
	// The UV transforms, `[scale, offset x, offset y, 0]`, of the plain drapes that
	// `programs_terrain_hillshade` composites under and over the slopes' own.
	below_coords:  [4]f32,
	above_coords:  [4]f32,
	// Vertical midpoint curvature of `log2(stretch)` along east and north
	// (`center - corner_avg`), weighted by `4 * row_t * (1 - row_t)`.
	scale_curve:   [2]f32,
	pad0:          f32,
	pad1:          f32,
}

// The standard method's `curve_rate` and `curve_scale` for `exaggeration`,
// which scale a slope `s` from 0 to π/2 exponentially to
// `(b^s - 1) / (b^(π/2) - 1) * π/2`, of the base `b = 1.875 - 1.75 *
// exaggeration`.
@(private, require_results)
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
	accent:             [4]f32,
	// The light directions, one for each light source: `[sin(az) * cos(alt),
	// -cos(az) * cos(alt), sin(alt), az]`.
	light_dirs:         [MAX_ILLUMINATION_SOURCES][4]f32,
	shadows:            [MAX_ILLUMINATION_SOURCES][4]f32,
	highlights:         [MAX_ILLUMINATION_SOURCES][4]f32,
	exaggeration:       f32,
	method:             i32,
	num_lights:         i32,
	lighting_mix:       f32,
	// How the standard method scales a slope `s`, in radians:
	// `(exp2(curve_rate * s) - 1) * curve_scale`, or `s` itself where
	// `curve_rate` is 0.
	curve_rate:         f32,
	curve_scale:        f32,
	// Whether `programs_terrain_hillshade` composites a plain drape under and over
	// the slopes' own: 0 or 1.
	has_below:          i32,
	has_above:          i32,
	// The unit vector `[-sin(az), cos(az)]` of the first light's azimuth, whose dot
	// product with a slope's direction is the sine of the angle between them.
	azimuth_dir:        [2]f32,
	// What the standard method multiplies its colors by: twice the exaggeration, at
	// most 1.
	standard_intensity: f32,
	pad0:               f32,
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
