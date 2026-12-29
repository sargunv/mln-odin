package mln_style

// How finely tile geometry is split so the vertex shader can bend it onto
// the globe. Derived from MapLibre GL JS's subdivision granularity settings.
//
// Build one with `subdivision_granularity_expression_make`.
// derive(Wire)
Subdivision_Granularity_Expression :: struct {
	base_zoom_granularity: u32,
	min_granularity:       u32,
	surface_granularity:   u32,
}

@(require_results)
subdivision_granularity_expression_make :: proc(
	base_zoom_granularity: u32,
	min_granularity: u32,
) -> Subdivision_Granularity_Expression {
	assert(min_granularity <= base_zoom_granularity || base_zoom_granularity == 0)
	return Subdivision_Granularity_Expression {
		base_zoom_granularity = base_zoom_granularity,
		min_granularity = min_granularity,
	}
}

// Sets the granularity at zoom 0 of a second rule, which halves every
// second zoom level instead of every level.
@(require_results)
subdivision_granularity_expression_with_surface_granularity :: proc(
	e: Subdivision_Granularity_Expression,
	surface_granularity: u32,
) -> Subdivision_Granularity_Expression {
	e := e
	e.surface_granularity = surface_granularity
	return e
}

// The base granularity halves with every zoom level, down to the
// minimum and never below 1. The surface granularity halves every
// second zoom level: a chord's distance from the sphere falls with the
// square of its length, so this keeps that distance about the same in
// pixels at every zoom level. A tile gets the finer of the two.
@(require_results)
subdivision_granularity_expression_granularity_for_zoom_level :: proc(
	e: Subdivision_Granularity_Expression,
	zoom: u8,
) -> u32 {
	surface_zoom := zoom / 2
	base := e.base_zoom_granularity >> zoom if zoom < 32 else 0
	surface := e.surface_granularity >> surface_zoom if surface_zoom < 32 else 0
	return max(base, surface, e.min_granularity, 1)
}

// The setting that splits nothing is `SUBDIVISION_GRANULARITY_SETTING_NONE`,
// not the zero value.
// derive(Wire)
Subdivision_Granularity_Setting :: struct {
	fill:    Subdivision_Granularity_Expression,
	line:    Subdivision_Granularity_Expression,
	tile:    Subdivision_Granularity_Expression,
	stencil: Subdivision_Granularity_Expression,
	// Minimum cells per tile axis for geometry sampling the terrain at its vertices.
	terrain: u32,
	// Circle vertices per axis: 1, 3, 5 or 7.
	circle:  u8,
}

SUBDIVISION_GRANULARITY_SETTING_NONE :: Subdivision_Granularity_Setting {
	terrain = 1,
	circle  = 1,
}

// The granularities that the globe draws with.
SUBDIVISION_GRANULARITY_SETTING_GLOBE :: Subdivision_Granularity_Setting {
	fill = {base_zoom_granularity = 128, min_granularity = 2, surface_granularity = 32},
	line = {base_zoom_granularity = 512},
	tile = {base_zoom_granularity = 128, min_granularity = 32},
	stencil = {base_zoom_granularity = 128, min_granularity = 1, surface_granularity = 32},
	terrain = 1,
	circle = 3,
}
