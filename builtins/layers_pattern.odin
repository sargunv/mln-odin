package mln_builtins

// Used only with a layer type that draws patterns.
@(require) import "core:math" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import mln_engine "mln:engine" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import mln_style "mln:style" // feature: layer-background, layer-fill, layer-fill-extrusion
@(require) import "mln:support" // feature: layer-background, layer-fill, layer-fill-extrusion

// The MSL that the background, fill and fill extrusion programs share to draw
// patterns, and the tile corner they place a pattern from.

when FEATURE_LAYER_BACKGROUND || FEATURE_LAYER_FILL || FEATURE_LAYER_FILL_EXTRUSION {
	// The upper and lower 16 bits of where `tile_id`'s corner is in pixels at
	// `int_zoom`, the integer zoom patterns are laid out at, from the west
	// edge of world copy 0 and the top of the map, as `get_pattern_pos` takes
	// them. Each half is an integer that an `f32` holds exactly.
	@(private, require_results)
	pattern_pixel_coord :: proc(tile_id: mln_engine.Unwrapped_Tile_ID, int_zoom: u8) -> (upper, lower: [2]f32) {
		canonical := tile_id.canonical
		tile_size := math.floor(mln_style.TILE_SIZE_D * mln_engine.zoom_scale(f64(int_zoom) - f64(canonical.z)))
		column := f64(canonical.x) + f64(tile_id.wrap) * mln_engine.zoom_scale(f64(canonical.z))
		for corner, axis in ([2]f64{tile_size * column, tile_size * f64(canonical.y)}) {
			pixel := support.saturating_cast(i64, corner)
			upper[axis] = f32(pixel >> 16)
			lower[axis] = f32(pixel & 0xFFFF)
		}
		return upper, lower
	}

	// `get_pattern_pos`, the position in a pattern of a point in a tile, for
	// the programs that draw a pattern, in MSL.
	@(private)
	MSL_PATTERN_POS :: `
// Unpack pattern position
inline float2 get_pattern_pos(const float2 pixel_coord_upper, const float2 pixel_coord_lower,
                     const float2 pattern_size, const float tile_units_to_pixels, const float2 pos) {
    const float2 offset = glMod(glMod(glMod(pixel_coord_upper, pattern_size) * 256.0, pattern_size) * 256.0 + pixel_coord_lower, pattern_size);
    return (tile_units_to_pixels * pos + offset) / pattern_size;
}
`
}
