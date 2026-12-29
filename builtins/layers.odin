package mln_builtins

import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// The style specification's layer types: their render halves, whose style
// halves are style's (`layers_*` files), through the engine's layer contract
// (engine's `layer_*` files). Each type's files hold its render layer, its
// programs, their blocks and shaders, and its layout, bucket and meshes;
// symbol's hold its participant in placement too, through the engine's
// placement contract (engine's placement.odin).

// Adds the enabled built-in layer types, each as its file's `<type>_register`
// does. Fails for a name that an earlier call took. The error lives in temp
// memory.
register_layer_types :: proc(builder: ^mln_engine.Registry_Builder) -> (err: mln_style.Register_Error) {
	when FEATURE_LAYER_FILL {
		fill_register(builder) or_return
	}
	when FEATURE_LAYER_LINE {
		line_register(builder) or_return
	}
	when FEATURE_LAYER_CIRCLE {
		circle_register(builder) or_return
	}
	when FEATURE_LAYER_RASTER {
		raster_register(builder) or_return
	}
	when FEATURE_LAYER_BACKGROUND {
		background_register(builder) or_return
	}
	when FEATURE_LAYER_HILLSHADE {
		hillshade_register(builder) or_return
	}
	when FEATURE_LAYER_COLOR_RELIEF {
		color_relief_register(builder) or_return
	}
	when FEATURE_LAYER_FILL_EXTRUSION {
		fill_extrusion_register(builder) or_return
	}
	when FEATURE_LAYER_HEATMAP {
		heatmap_register(builder) or_return
	}
	when FEATURE_LAYER_SYMBOL {
		symbol_register(builder) or_return
	}
	return nil
}

// An explicit per-layer `*-lighting-mix` override, or nil when unset
// (`NO_NUMBER`) so a draped layer inherits `light.ground-lighting-mix`.
@(private, require_results)
draped_lighting_mix :: proc(raw: f32) -> Maybe(f32) {
	return raw if raw > mln_style.NO_NUMBER else nil
}

// The resolved lighting mix for a draped layer's fragment shader: `0` when
// deferring lighting to the terrain surface (which uses DEM normals instead),
// otherwise the layer's override or `light.ground-lighting-mix`.
@(private, require_results)
layer_lighting_mix :: proc(frame: ^mln_engine.Layer_Frame, raw: f32) -> f32 {
	if mln_engine.layer_frame_defers_ground_lighting(frame) {
		return 0.0
	}
	return mln_style.light_properties_resolved_ground_lighting_mix(frame.light, raw)
}

// Orders features by their sort keys, as a layer's `*-sort-key` asks: a
// later feature goes before earlier ones with an equal key, and features
// with a NaN key go first.
@(private)
sort_by_sort_key :: proc(features: []$T, $sort_key: proc(feature: ^T) -> f32) {
	slice.reverse(features)
	// Stable, so the reversal orders the features with equal keys.
	mln_style.sort_by(features, proc(a, b: ^T) -> slice.Ordering {
		return compare_sort_keys(sort_key(a), sort_key(b))
	})
}

// The order of two sort keys that `sort_by_sort_key` sorts by: NaN
// first, and zeros of either sign equal.
@(private, require_results)
compare_sort_keys :: proc(a, b: f32) -> slice.Ordering {
	switch {
	case a < b:
		return .Less
	case a > b:
		return .Greater
	case a == b:
		return .Equal
	}
	// A NaN goes before any number.
	return slice.cmp(int(b != b), int(a != a))
}

// Whether every texel of `image` is opaque, so that a draw of it at full
// opacity covers what is under it.
@(private, require_results)
opaque_image :: proc(image: ^mln_style.Premultiplied_Image) -> bool {
	if len(image.data) == 0 {
		return false
	}
	for at := 0; at + 4 <= len(image.data); at += 4 {
		if image.data[at + 3] != max(u8) {
			return false
		}
	}
	return true
}

// How a draw of a 2D layer that is `opaque` blends and draws: an opaque
// one draws unblended, which its alpha of 1 makes the same as blending it,
// and writes the layer's depth, in the opaque pass where its layer draws
// there; another blends, in the translucent pass.
@(private, require_results)
opaque_2d :: proc(opaque: bool, order: i64) -> (color_mode: mln_gfx.Color_Mode, draw: mln_engine.Draw) {
	mask: mln_gfx.Depth_Mask_Type
	if opaque {
		color_mode, mask = mln_gfx.COLOR_MODE_UNBLENDED, .Read_Write
	} else {
		color_mode, mask = mln_gfx.COLOR_MODE_ALPHA_BLENDED, .Read_Only
	}
	draw = mln_engine.DRAW_DEFAULT
	draw.order = order
	draw.opaque = opaque
	draw.depth = mln_engine.Depth_Layer {
		sub_layer = .L0,
		mask      = mask,
	}
	return color_mode, draw
}

// Whether flat draws in `projection` on a device of `caps` clip their
// tiles in their fragment shader (`TILE_CLIP`) by default, rather than to
// the tiles' stencil masks.
@(private, require_results)
shader_tile_clip :: proc(caps: ^mln_gfx.Caps, projection: mln_gfx.Projection_Variant) -> bool {
	return caps.shader_tile_clip && !mln_gfx.projection_variant_is_globe(projection)
}

// The defines of the fill and line programs: `TILE_CLIP` clips a draw to its
// tile in the fragment shader rather than against a stencil mask
// (`mln_gfx.Caps.shader_tile_clip`).
@(private, rodata)
tile_clip_defines := [?]string{"TILE_CLIP"}

// Whether `tiles` are pairwise disjoint in tile space (no duplicates and no
// ancestor/descendant pair within the same world copy). Flat 2D fill and line
// layers on backends with `mln_gfx.Caps.shader_tile_clip`
// clip disjoint tiles in their shader rather than drawing per-tile stencil masks.
@(private, require_results)
tiles_are_disjoint :: proc(tiles: []mln_engine.Unwrapped_Tile_ID) -> bool {
	if len(tiles) <= 1 {
		return true
	}
	list := slice.clone(tiles, context.temp_allocator)
	min_z := list[0].canonical.z
	for tile in list {
		min_z = min(min_z, tile.canonical.z)
	}
	support.sort_unstable_by_cmp(list, mln_engine.unwrapped_tile_id_cmp)
	for tile, i in list[1:] {
		if list[i] == tile {
			return false
		}
	}
	for tile in list {
		// Scaled as a `Data_Tile_ID`, since `canonical_tile_id_scaled_to`
		// asserts that the zoom is at most 32, which a source's can be past.
		id := mln_engine.data_tile_id_from_canonical_tile_id(tile.canonical)
		z := tile.canonical.z
		for z > min_z {
			z -= 1
			ancestor := mln_engine.Unwrapped_Tile_ID{tile.wrap, mln_engine.data_tile_id_scaled_to(id, z).canonical}
			if _, found := slice.binary_search_by(list, ancestor, mln_engine.unwrapped_tile_id_cmp); found {
				return false
			}
		}
	}
	return true
}

// Whether the segment `(a, b)` lies along or beyond one edge of the tile
// buffer, so it is a tile-cut boundary rather than a real feature edge.
@(private, require_results)
is_boundary_edge :: proc(a, b: [2]i16) -> bool {
	outside :: proc(v: i16) -> bool {
		return v < 0 || i32(v) > mln_style.EXTENT
	}
	return (a.x == b.x && outside(a.x)) || (a.y == b.y && outside(a.y))
}

@(private, require_results)
mercator_tile_units_per_meter :: proc(tile: mln_style.Canonical_Tile_ID) -> f64 {
	tiles := support.powi(f64(2.0), i32(tile.z))
	latitude := support.atan(support.sinh(f64(math.PI) * (1.0 - 2.0 * (f64(tile.y) + 0.5) / tiles)))
	return f64(mln_style.EXTENT) * tiles / (math.cos(latitude) * mln_engine.M2PI * mln_style.EARTH_RADIUS_M)
}

// The tile units in a meter on the ground at the center of `tile` in
// `world`'s projection, or on a Mercator map where the projection gives no
// frame there.
@(private, require_results)
tile_units_per_ground_meter :: proc(world: ^mln_style.World_Mapping, tile: mln_style.Canonical_Tile_ID) -> f64 {
	tile := tile
	center := f64(mln_style.EXTENT) / 2.0
	frame, ok := mln_style.world_mapping_tile_ground_frame(world, &tile, {center, center})
	if !ok {
		return mercator_tile_units_per_meter(tile)
	}
	return math.sqrt(linalg.length(frame.east) * linalg.length(frame.north))
}
