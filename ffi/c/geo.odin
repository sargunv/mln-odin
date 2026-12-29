package mln_ffi_c

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"

// The headers' geometry values: coordinates and bounds, screen points, insets,
// focuses, GeoJSON geometries and tile IDs, checked as they enter and
// converted to the core's types.

// A coordinate with a finite latitude from -90 to 90 and a finite longitude,
// which keeps the copy of the world that the longitude names.
@(private)
lat_lng :: proc(coordinate: mln_lat_lng) -> (result: mln_style.Lat_Lng, err: Error) {
	latitude, longitude := coordinate.latitude, coordinate.longitude
	if !(-90.0 <= latitude && latitude <= 90.0) || !support.is_finite(longitude) {
		return {}, error_invalid_argument("latitude must be finite and within [-90, 90], and longitude must be finite")
	}
	value, style_err := mln_style.lat_lng_make(latitude, longitude)
	error_from_error(style_err) or_return
	return value, nil
}

@(private, require_results)
from_lat_lng :: proc(coordinate: mln_style.Lat_Lng) -> mln_lat_lng {
	return mln_lat_lng{latitude = coordinate.lat, longitude = coordinate.lon}
}

// Each coordinate of a caller's array, checked: `count` of them at
// `coordinates`, which may be null only when `count` is 0. Returns memory from
// `allocator`; free it with `delete`.
//
// `coordinates` is null or points to `count` readable coordinates.
@(private)
lat_lngs :: proc(
	coordinates: ^mln_lat_lng,
	count: uint,
	allocator := context.allocator,
) -> (
	result: [dynamic]mln_style.Lat_Lng,
	err: Error,
) {
	if count == 0 {
		return make([dynamic]mln_style.Lat_Lng, allocator), nil
	}
	if coordinates == nil {
		return nil, error_invalid_argument("coordinates must not be null")
	}
	values := make([dynamic]mln_style.Lat_Lng, 0, int(count), allocator)
	defer if err != nil {
		delete(values)
	}
	for item in slice.from_ptr(coordinates, int(count)) {
		append(&values, lat_lng(item) or_return)
	}
	return values, nil
}

// Bounds whose corners are coordinates, with the southwest corner south and
// west of the northeast one.
@(private)
lat_lng_bounds :: proc(bounds: mln_lat_lng_bounds) -> (result: mln_style.Lat_Lng_Bounds, err: Error) {
	southwest := lat_lng(bounds.southwest) or_return
	northeast := lat_lng(bounds.northeast) or_return
	if southwest.lat > northeast.lat || southwest.lon > northeast.lon {
		return {}, error_invalid_argument("bounds southwest must be less than or equal to northeast")
	}
	return mln_style.lat_lng_bounds_hull(southwest, northeast), nil
}

@(private, require_results)
from_lat_lng_bounds :: proc(bounds: mln_style.Lat_Lng_Bounds) -> mln_lat_lng_bounds {
	return mln_lat_lng_bounds{southwest = from_lat_lng(bounds.sw), northeast = from_lat_lng(bounds.ne)}
}

// The GeoJSON geometry object that `json_` holds, parsed on the parse
// thread. `name` names it in diagnostics. Returns memory from `allocator`; free
// it with `geo_types.geometry_destroy`.
@(private)
geo_geometry :: proc(
	json_: string,
	name: string,
	allocator := context.allocator,
) -> (
	result: geo_types.Geometry(f64),
	err: Error,
) {
	if json_ == "" {
		return {}, error_invalid_argumentf("%s must not be empty", name)
	}
	Captures :: struct {
		// Borrowed: `run`'s caller waits.
		json:      string,
		name:      string,
		allocator: runtime.Allocator,
	}
	Parsed :: struct {
		value: geo_types.Geometry(f64), // Owned.
		err:   Error,
	}
	parse :: proc(
		json_: string,
		name: string,
		allocator: runtime.Allocator,
	) -> (
		value: geo_types.Geometry(f64),
		err: Error,
	) {
		geo_json, json_err := geojson.geo_json_from_json_str(json_, allocator)
		if json_err != nil {
			what := "is invalid" if serde_json.error_is_data(json_err) else "is not valid JSON"
			return {}, error_invalid_argumentf("%s %s: %s", name, what, serde_json.error_text(json_err))
		}
		geometry, ok := geo_json.(geojson.Geometry)
		if !ok {
			geojson.geo_json_destroy(&geo_json, allocator)
			return {}, error_invalid_argumentf("%s must contain one GeoJSON Geometry", name)
		}
		converted, geometry_err := mln_style.geometry(geometry, allocator)
		if geometry_err != nil {
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "%s is invalid: ", name)
			geojson.error_format(&b, geometry_err)
			return {}, error_invalid_argument(strings.to_string(b))
		}
		return converted, nil
	}
	parsed := run(support.task_make(Captures{json_, name, allocator}, proc(captures: ^Captures, out: ^Parsed) {
			out.value, out.err = parse(captures.json, captures.name, captures.allocator)
		})) or_return
	return parsed.value, parsed.err
}

// A screen point with finite members.
@(private)
screen_point :: proc(point: mln_screen_point) -> (result: mln_engine.Screen_Coordinate, err: Error) {
	if !support.is_finite(point.x) || !support.is_finite(point.y) {
		return {}, error_invalid_argument("screen point values must be finite")
	}
	return mln_engine.Screen_Coordinate{point.x, point.y}, nil
}

@(private, require_results)
from_screen_point :: proc(point: mln_engine.Screen_Coordinate) -> mln_screen_point {
	return mln_screen_point{x = point.x, y = point.y}
}

// Each point of a caller's array, checked, as `lat_lngs` reads
// coordinates. Returns memory from `allocator`.
//
// `points` is null or points to `count` readable points.
@(private)
screen_points :: proc(
	points: ^mln_screen_point,
	count: uint,
	allocator := context.allocator,
) -> (
	result: []mln_engine.Screen_Coordinate,
	err: Error,
) {
	if count == 0 {
		return nil, nil
	}
	if points == nil {
		return nil, error_invalid_argument("points must not be null")
	}
	values := make([dynamic]mln_engine.Screen_Coordinate, 0, int(count), allocator)
	defer if err != nil {
		delete(values)
	}
	for item in slice.from_ptr(points, int(count)) {
		append(&values, screen_point(item) or_return)
	}
	return values[:], nil
}

// Insets that are finite and at least 0. `name` names them in diagnostics.
@(private)
edge_insets :: proc(insets: mln_edge_insets, name: string) -> (result: mln_engine.Edge_Insets, err: Error) {
	for value in ([4]f64{insets.top, insets.left, insets.bottom, insets.right}) {
		if !(support.is_finite(value) && value >= 0.0) {
			return {}, error_invalid_argumentf("%s values must be finite and greater than or equal to 0", name)
		}
	}
	return mln_engine.Edge_Insets{top = insets.top, left = insets.left, bottom = insets.bottom, right = insets.right},
		nil
}

@(private, require_results)
from_edge_insets :: proc(insets: mln_engine.Edge_Insets) -> mln_edge_insets {
	return mln_edge_insets{top = insets.top, left = insets.left, bottom = insets.bottom, right = insets.right}
}

// A focus within 0 to 1 on both axes. `owner` names what it belongs to in
// diagnostics.
@(private)
focus :: proc(focus_: mln_focus, owner: string) -> (result: mln_engine.Focus, err: Error) {
	value := mln_engine.Focus{focus_.x, focus_.y}
	if !mln_engine.focus_is_valid(value) {
		return {}, error_invalid_argumentf("%s focus must be within 0 and 1", owner)
	}
	return value, nil
}

@(private, require_results)
from_focus :: proc(focus_: mln_engine.Focus) -> mln_focus {
	return mln_focus{x = focus_.x, y = focus_.y}
}

// A tile ID at a zoom from 0 to 32 whose `x` and `y` are within the zoom.
@(private)
canonical_tile_id :: proc(
	tile: mln_canonical_tile_id,
	name: string,
) -> (
	result: mln_style.Canonical_Tile_ID,
	err: Error,
) {
	z, fits := support.try_int_cast(u8, tile.z)
	if !fits {
		return {}, error_invalid_argumentf("%s.z %d exceeds maximum 32", name, tile.z)
	}
	id, id_err := mln_style.canonical_tile_id_make_checked(z, tile.x, tile.y)
	if id_err != nil {
		return {}, error_invalid_argumentf("%s: %s", name, id_err.message)
	}
	return id, nil
}
