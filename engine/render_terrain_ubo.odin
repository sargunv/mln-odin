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
	// `{u_offset, v_offset, u_scale, v_scale}` for flat Mercator tile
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
// (`Terrain_Props`), which its vertex stage reads, and per-frame shadow
// receiver parameters, which its fragment stage reads under `SHADOWS`.
// derive(UniformBlock)
Terrain_Surface_UBO :: struct #align (16) {
	unpack:            [4]f32,
	unpack_scale:      f32,
	exaggeration:      f32,
	skirt_length:      f32,
	pad0:              f32,
	// `{ground_darkening, depth_bias, 0.0, 0.0}`.
	shadow_params:     [4]f32,
	// `{shear_u, shear_v, z_scale, z_offset}` for flat Mercator elevation terms.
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

// The block of a shadow-receiving surface with per-frame shadow state.
@(require_results)
terrain_surface_ubo_with_shadow :: proc(
	props: ^Terrain_Props,
	shadow_params: [4]f32,
	shadow_frame: Shadow_Frame_Receiver,
) -> Terrain_Surface_UBO {
	block := terrain_surface_ubo_make(props)
	block.shadow_params = shadow_params
	block.shadow_flat_z = shadow_frame.flat_z
	block.shadow_globe_row0 = shadow_frame.globe_rows[0]
	block.shadow_globe_row1 = shadow_frame.globe_rows[1]
	block.shadow_globe_row2 = shadow_frame.globe_rows[2]
	return block
}
