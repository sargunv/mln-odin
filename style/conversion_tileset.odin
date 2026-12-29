package mln_style

import "base:runtime"
import "core:fmt"
import "mln:support"

// The member `name` of `value` as `read` reads it, or nil without one. The
// error names the member when `read` rejects it; it lives in temp memory.
// What it reads borrows what `value` borrows, or comes from the memory that
// `read` chooses; the second form gives it `data`.
@(private)
optional_member :: proc {
	optional_member_plain,
	optional_member_data,
}

@(private)
optional_member_plain :: proc(
	value: ^Convertible,
	name: string,
	read: proc(member: ^Convertible) -> (value: $T, ok: bool),
) -> (
	member: Maybe(T),
	err: Maybe(string),
) {
	return optional_member_data(
		value,
		name,
		proc(member: ^Convertible, read: proc(member: ^Convertible) -> (value: T, ok: bool)) -> (value: T, ok: bool) {
			return read(member)
		},
		read,
	)
}

@(private)
optional_member_data :: proc(
	value: ^Convertible,
	name: string,
	read: proc(member: ^Convertible, data: $D) -> (value: $T, ok: bool),
	data: D,
) -> (
	member: Maybe(T),
	err: Maybe(string),
) {
	view, has_member := convertible_object_member(value, name)
	if !has_member {
		return nil, nil
	}
	read_value, ok := read(&view, data)
	if !ok {
		return nil, fmt.tprintf("invalid %s", name)
	}
	return read_value, nil
}

// The tileset members of `value`, a TileJSON document or a style source, whose tiles are of the
// kind `tiles`, which decides its kind-specific members. The error lives in temp memory.
// Returns memory from `allocator`; free it with `partial_tileset_destroy`.
@(private)
convert_tileset :: proc(
	value: ^Convertible,
	tiles: Source_Kind,
	allocator := context.allocator,
) -> (
	tileset: Partial_Tileset,
	err: Maybe(string),
) {
	partial := Partial_Tileset {
		allocator = allocator,
	}
	defer if err != nil {
		partial_tileset_destroy(&partial)
	}
	partial.raster_encoding, partial.vector_encoding = encoding(value, tiles) or_return
	partial.tiles = optional_member(value, "tiles", strings_, allocator) or_return
	partial.min_zoom = optional_member(value, "minzoom", zoom) or_return
	partial.max_zoom = optional_member(value, "maxzoom", zoom) or_return
	partial.attribution = optional_member(value, "attribution", convertible_to_string, allocator) or_return
	partial.scheme = optional_member(value, "scheme", proc(member: ^Convertible) -> (scheme: Scheme, ok: bool) {
		name := convertible_to_string(member, context.temp_allocator) or_return
		switch name {
		case "xyz":
			return .Xyz, true
		case "tms":
			return .Tms, true
		}
		return {}, false
	}) or_return
	partial.bounds = optional_member(value, "bounds", bounds) or_return
	if tiles == .Geometry {
		partial.sparse = optional_member(value, "sparse", convertible_to_bool) or_return
	}
	return partial, nil
}

// A zoom level from 0 to 255.
@(private = "file")
zoom :: proc(value: ^Convertible) -> (level: u8, ok: bool) {
	number := convertible_to_number(value) or_return
	if !(number >= 0.0 && number <= f32(max(u8))) {
		return {}, false
	}
	return support.saturating_cast(u8, number), true
}

// Returns memory from `allocator`; free it with `delete` (and each string
// with it).
@(private = "file")
strings_ :: proc(value: ^Convertible, allocator: runtime.Allocator) -> (list: [dynamic]string, ok: bool) {
	if !convertible_is_array(value) {
		return {}, false
	}
	collected := make([dynamic]string, 0, convertible_array_length(value), allocator)
	for i in 0 ..< convertible_array_length(value) {
		member := convertible_array_member(value, i)
		text, is_string := convertible_to_string(&member, allocator)
		if !is_string {
			converted_value_destroy(&collected, allocator)
			return {}, false
		}
		append(&collected, text)
	}
	return collected, true
}

// `[west, south, east, north]`, clamped to the world's longitudes and latitudes.
@(private = "file")
bounds :: proc(value: ^Convertible) -> (box: Lat_Lng_Bounds, ok: bool) {
	if !convertible_is_array(value) || convertible_array_length(value) != 4 {
		return {}, false
	}
	// West, south, east, north.
	sides: [4]f64
	for &side, i in sides {
		member := convertible_array_member(value, i)
		side = convertible_to_double(&member) or_return
	}
	west, east := sides[0], sides[2]
	south, north := clamp_f64(sides[1], -90.0, 90.0), clamp_f64(sides[3], -90.0, 90.0)
	if west > east || south > north {
		return {}, false
	}
	southwest, southwest_err := lat_lng_make(south, support.max_num(west, -180.0))
	if southwest_err != nil {
		return {}, false
	}
	northeast, northeast_err := lat_lng_make(north, support.min_num(east, 180.0))
	if northeast_err != nil {
		return {}, false
	}
	return lat_lng_bounds_hull(southwest, northeast), true
}

// The `encoding` of a source of vector or raster-dem tiles; other sources have none. A `custom`
// encoding's factors belong to it, so an object that sets `encoding` replaces another's whole,
// factors included, and factors without an `encoding` beside them do nothing. The error lives in
// temp memory.
@(private = "file")
encoding :: proc(
	value: ^Convertible,
	tiles: Source_Kind,
) -> (
	raster_encoding: Maybe(Raster_Encoding),
	vector_encoding: Maybe(Vector_Encoding),
	err: Maybe(string),
) {
	member := optional_member(value, "encoding", convertible_to_string, context.temp_allocator) or_return
	name, has_encoding := member.?
	if !has_encoding {
		return
	}
	factor :: proc(value: ^Convertible, name: string, default: f32) -> (factor: f32, err: Maybe(string)) {
		member := optional_member(value, name, convertible_to_number) or_return
		return member.? or_else default, nil
	}
	#partial switch tiles {
	case .Geometry:
		switch name {
		case "mvt":
			return nil, .Mapbox, nil
		case "mlt":
			return nil, .Mlt, nil
		}
		return nil, nil, "invalid encoding: a vector source's is 'mvt' or 'mlt'"
	case .Raster_Dem:
		switch name {
		case "mapbox":
			return Raster_Encoding(Raster_Encoding_Mapbox{}), nil, nil
		case "terrarium":
			return Raster_Encoding(Raster_Encoding_Terrarium{}), nil, nil
		case "custom":
			custom := Raster_Encoding_Custom {
				red_factor   = factor(value, "redFactor", 1.0) or_return,
				green_factor = factor(value, "greenFactor", 1.0) or_return,
				blue_factor  = factor(value, "blueFactor", 1.0) or_return,
				base_shift   = factor(value, "baseShift", 0.0) or_return,
			}
			return Raster_Encoding(custom), nil, nil
		}
		return nil, nil, "invalid encoding: a raster-dem source's is 'mapbox', 'terrarium' or 'custom'"
	}
	return
}
