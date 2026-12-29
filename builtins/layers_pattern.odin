package mln_builtins

// Used only with a layer type that draws patterns.
@(require) import mln_engine "mln:engine" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import "mln:support" // feature: layer-background, layer-fill, layer-fill-extrusion

// The shader text that the background, fill and fill extrusion programs share to draw
// patterns, and the tile corner they place a pattern from.

when FEATURE_LAYER_BACKGROUND || FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION {
	// The upper and lower 16 bits of where `tile_id`'s corner is in pixels at
	// `int_zoom`, the integer zoom patterns are laid out at, from the west
	// edge of world copy 0 and the top of the map, as `get_pattern_pos` takes
	// them. Each half is an integer that an `f32` holds exactly.
	@(private, require_results)
	pattern_pixel_coord :: proc(tile_id: mln_engine.Unwrapped_Tile_ID, int_zoom: u8) -> (upper, lower: [2]f32) {
		canonical := tile_id.canonical
		tile_size := support.floor(mln_style.TILE_SIZE_D * mln_engine.zoom_scale(f64(int_zoom) - f64(canonical.z)))
		column := f64(canonical.x) + f64(tile_id.wrap) * mln_engine.zoom_scale(f64(canonical.z))
		for corner, axis in ([2]f64{tile_size * column, tile_size * f64(canonical.y)}) {
			pixel := support.saturating_cast(i64, corner)
			upper[axis] = f32(pixel >> 16)
			lower[axis] = f32(pixel & 0xFFFF)
		}
		return upper, lower
	}

	// `get_pattern_pos`, the position in a pattern of a point in a tile, for
	// the programs that draw a pattern, in WGSL.
	@(private)
	WGSL_PATTERN_POS :: `
// Get pattern position for texture atlas lookups
fn get_pattern_pos(pixel_coord_upper: vec2<f32>, pixel_coord_lower: vec2<f32>,
                   pattern_size: vec2<f32>, tile_units_to_pixels: f32, pos: vec2<f32>) -> vec2<f32> {
    let offset_a = gl_mod(pixel_coord_upper, pattern_size) * 256.0;
    let offset_b = gl_mod(offset_a, pattern_size) * 256.0 + pixel_coord_lower;
    let offset = gl_mod(offset_b, pattern_size);
    return (tile_units_to_pixels * pos + offset) / pattern_size;
}
`

	// `get_pattern_pos` in MSL.
	@(private)
	MSL_PATTERN_POS :: `
// Unpack pattern position
inline float2 get_pattern_pos(const float2 pixel_coord_upper, const float2 pixel_coord_lower,
                     const float2 pattern_size, const float tile_units_to_pixels, const float2 pos) {
    const float2 offset = glMod(glMod(glMod(pixel_coord_upper, pattern_size) * 256.0, pattern_size) * 256.0 + pixel_coord_lower, pattern_size);
    return (tile_units_to_pixels * pos + offset) / pattern_size;
}
`

	// `get_pattern_pos` in HLSL. The two 16-bit halves are reduced separately to
	// retain precision at high zoom.
	@(private)
	HLSL_PATTERN_POS :: `
float2 get_pattern_pos(const float2 pixel_coord_upper, const float2 pixel_coord_lower,
                     const float2 pattern_size, const float tile_units_to_pixels, const float2 pos) {
    float2 offset = modulo(modulo(modulo(pixel_coord_upper, pattern_size) * 256.0, pattern_size) * 256.0 + pixel_coord_lower, pattern_size);
    return (tile_units_to_pixels * pos + offset) / pattern_size;
}
`

	// `get_pattern_pos` in GLSL.
	@(private)
	GLSL_PATTERN_POS :: `
// The offset depends on how many pixels are between the world origin and the edge of the tile:
// vec2 offset = mod(pixel_coord, size)
//
// At high zoom levels there are a ton of pixels between the world origin and the edge of the tile.
// The glsl spec only guarantees 16 bits of precision for highp floats. We need more than that.
//
// The pixel_coord is passed in as two 16 bit values:
// pixel_coord_upper = floor(pixel_coord / 2^16)
// pixel_coord_lower = mod(pixel_coord, 2^16)
//
// The offset is calculated in a series of steps that should preserve this precision:
vec2 get_pattern_pos(const vec2 pixel_coord_upper, const vec2 pixel_coord_lower,
                     const vec2 pattern_size, const float tile_units_to_pixels, const vec2 pos) {
    vec2 offset = mod(mod(mod(pixel_coord_upper, pattern_size) * 256.0, pattern_size) * 256.0 + pixel_coord_lower, pattern_size);
    return (tile_units_to_pixels * pos + offset) / pattern_size;
}
`
}
