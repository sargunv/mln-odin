package mln_engine

// The terrain's uniform blocks.

// A terrain tile's draw block, an entry of the storage buffer that the
// terrain's draws index by `globalIndex`. The tile projects through its
// entry of the programs' `mln_gfx.PROJECTION` buffer.
// derive(UniformBlock)
Terrain_Drawable_UBO :: struct #align (16) {
	// Where the tile reads its DEM: the scale and offset that map the
	// tile's uv to the DEM's (`uv * scale + offset`), then the DEM's width
	// in pixels. A width of 0 is flat ground.
	dem_coords:   [4]f32,
	// Where the tile reads its drape: the scale and offset that map the
	// tile's uv to the drape texture's (`uv * scale + offset`), for
	// sampling an ancestor's stand-in drape while the tile's own drape
	// renders. Identity is `{1.0, 0.0, 0.0, 0.0}`.
	drape_coords: [4]f32,
	// Reciprocal horizontal meters per DEM texel along the grid axes at
	// the tile's north and south edges: `{inv_mx_n, inv_my_n, inv_mx_s, inv_my_s}`.
	dem_scale:    [4]f32,
	// `{origin_u, origin_v, du_dx, du_dy}` for flat Mercator tile
	// shadow coordinates when `SHADOWS` is enabled.
	shadow_flat:  [4]f32,
	// `{origin_u, origin_v, origin_z, 0.0}` for globe anchor-relative
	// shadow coordinates when `SHADOWS` is enabled.
	shadow_globe: [4]f32,
}

// How the terrain's surface stands: how its DEM's texels decode to
// heights, as `Dem_Unpack` does, the exaggeration, and how
// far the surface's skirts reach down. The first members of a
// `Terrain_Surface_UBO`.
//
Terrain_Props :: struct {
	// The weights of a texel's red, green and blue channels, from 0 to
	// 255, then the base added to their sum.
	unpack:       [4]f32,
	// What the sum is multiplied by, to meters.
	unpack_scale: f32,
	exaggeration: f32,
	// In meters.
	skirt_length: f32,
}

// The uniform block of the terrain's programs: how the surface stands
// (`Terrain_Props`), per-stack directional/ambient lighting (`LIGHTING`),
// and per-frame shadow receiver parameters (`SHADOWS`).
// derive(UniformBlock)
Terrain_Surface_UBO :: struct #align (16) {
	unpack:            [4]f32,
	unpack_scale:      f32,
	exaggeration:      f32,
	skirt_length:      f32,
	ground_darkening:  f32,
	// `{L_map.x, L_map.y, L_map.z, lighting_mix}`.
	light_dir:         [4]f32,
	// `{L_globe.x, L_globe.y, L_globe.z, projection_transition}`.
	globe_light_dir:   [4]f32,
	// `{ambient_r, ambient_g, ambient_b, shadow_intensity}`.
	light_ambient:     [4]f32,
	// `{direct_r, direct_g, direct_b, shadow_depth_bias}`.
	light_direct:      [4]f32,
	// `{shadow_penumbra, 0.0, 0.0, 0.0}`.
	shadow_filter:     [4]f32,
	// `{foreshortening, dv_dz, depth_scale, depth_offset}` for flat Mercator elevation terms.
	shadow_flat_z:     [4]f32,
	// Rows 0..2 of the globe shadow linear 3×3 transform (`w = 0`).
	shadow_globe_row0: [4]f32,
	shadow_globe_row1: [4]f32,
	shadow_globe_row2: [4]f32,
}

// The block of a surface that stands as `props` say.
@(require_results)
terrain_surface_ubo_make :: proc(props: ^Terrain_Props) -> Terrain_Surface_UBO {
	return {
		unpack = props.unpack,
		unpack_scale = props.unpack_scale,
		exaggeration = props.exaggeration,
		skirt_length = props.skirt_length,
	}
}

// The block of a surface with per-stack lighting and the state of `shadow`,
// nil for none.
@(private, require_results)
terrain_surface_ubo_for_frame :: proc(
	props: ^Terrain_Props,
	light: ^Ground_Light,
	lighting_mix, projection_transition: f32,
	shadow: ^Frame_Shadow,
) -> Terrain_Surface_UBO {
	block := terrain_surface_ubo_make(props)
	block.light_dir = {light.map_dir.x, light.map_dir.y, light.map_dir.z, lighting_mix}
	block.globe_light_dir = {light.globe_dir.x, light.globe_dir.y, light.globe_dir.z, projection_transition}
	block.light_ambient.rgb = light.ambient
	block.light_direct.rgb = light.direct
	if shadow != nil {
		params, receiver := &shadow.fit.params, &shadow.fit.frame_receiver
		block.ground_darkening = params.ground_darkening
		block.light_ambient.a = params.intensity
		block.light_direct.a = params.depth_bias
		block.shadow_filter.x = params.penumbra
		block.shadow_flat_z = receiver.flat_z
		block.shadow_globe_row0 = receiver.globe_rows[0]
		block.shadow_globe_row1 = receiver.globe_rows[1]
		block.shadow_globe_row2 = receiver.globe_rows[2]
	}
	return block
}
