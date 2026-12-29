package mln_gfx

// Which projection prelude a shader is compiled against, and whether its
// draws stand on terrain.
// derive(Debug)
Projection_Variant :: enum u8 {
	Mercator,
	Globe,
	// Mercator, standing on terrain: the draws read the heights of the
	// ground under their vertices as an attribute, and those that hide
	// behind the ground drawn in front of them read its depth.
	Terrain,
	// The globe, standing on terrain, as `Terrain` stands on Mercator.
	Globe_Terrain,
}

// The variant on the globe if `globe`, standing on terrain if `stands`.
@(require_results)
projection_variant_make :: proc(globe: bool, stands: bool) -> Projection_Variant {
	switch {
	case !globe && !stands:
		return .Mercator
	case globe && !stands:
		return .Globe
	case !globe && stands:
		return .Terrain
	}
	return .Globe_Terrain
}

// Whether it projects onto the globe.
@(require_results)
projection_variant_is_globe :: proc(v: Projection_Variant) -> bool {
	return v == .Globe || v == .Globe_Terrain
}

// Whether its draws stand on terrain.
@(require_results)
projection_variant_stands :: proc(v: Projection_Variant) -> bool {
	return v == .Terrain || v == .Globe_Terrain
}
