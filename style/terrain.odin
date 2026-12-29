package mln_style

import "base:runtime"
import "core:strings"
import "mln:support"

// The style's root `terrain`: the `raster-dem` source that gives the ground
// its elevation, and how much it exaggerates it.
//
// A style takes a terrain whose source it doesn't have, which waits for a
// source with that id, but not one whose source isn't a `raster-dem` source or
// whose exaggeration is below 0 or not finite.
//
// Free it with `terrain_destroy`. Style versions share one behind `arc`, which
// is zero in a terrain held by value.
Terrain :: struct {
	using arc:          support.Arc,
	// The id of the terrain's source. Owned.
	source:             string,
	// The factor that elevation is multiplied by, at least 0.
	exaggeration:       f32,
	contents_allocator: runtime.Allocator, // frees `source`
}

// The exaggeration of a terrain that doesn't set one.
TERRAIN_DEFAULT_EXAGGERATION :: f32(1.0)

// Copies `source` into `allocator`; free the terrain with `terrain_destroy`.
@(require_results)
terrain_make :: proc(source: string, allocator := context.allocator) -> Terrain {
	return Terrain {
		source = strings.clone(source, allocator),
		exaggeration = TERRAIN_DEFAULT_EXAGGERATION,
		contents_allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with `terrain_destroy`.
@(require_results)
terrain_clone :: proc(self: ^Terrain, allocator := context.allocator) -> Terrain {
	return Terrain {
		source = strings.clone(self.source, allocator),
		exaggeration = self.exaggeration,
		contents_allocator = allocator,
	}
}

// Leaves the zero value but for `arc`.
terrain_destroy :: proc(self: ^Terrain) {
	delete(self.source, self.contents_allocator)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(require_results)
terrain_equal :: proc(a, b: ^Terrain) -> bool {
	return a.source == b.source && a.exaggeration == b.exaggeration
}

// Converts the style's `terrain`. `ok` false, with `error` set, for a value
// that is no terrain. Returns memory from `allocator`; free it with
// `terrain_destroy`.
convert_terrain :: proc(
	value: ^Convertible,
	error: ^Convertible_Error,
	allocator := context.allocator,
) -> (
	terrain: Terrain,
	ok: bool,
) {
	if !convertible_is_object(value) {
		convertible_error_set(error, "terrain must be an object")
		return
	}

	source_member, has_source := convertible_object_member(value, "source")
	if !has_source {
		convertible_error_set(error, "terrain must have a source")
		return
	}
	source, is_string := convertible_to_string(&source_member, context.temp_allocator)
	if !is_string {
		convertible_error_set(error, "terrain source must be a string")
		return
	}

	exaggeration := TERRAIN_DEFAULT_EXAGGERATION
	if member, has_exaggeration := convertible_object_member(value, "exaggeration"); has_exaggeration {
		is_number: bool
		if exaggeration, is_number = convertible_to_number(&member); !is_number {
			convertible_error_set(error, "terrain exaggeration must be a number")
			return
		}
		if exaggeration < 0.0 {
			convertible_error_set(error, "terrain exaggeration must be at least 0")
			return
		}
	}

	terrain = terrain_make(source, allocator)
	terrain.exaggeration = exaggeration
	return terrain, true
}
