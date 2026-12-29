#+test
#+private file
package mln_ffi_c

import "core:math"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

@(test)
geo__tests__coordinates_must_be_on_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	inside, err := lat_lng(mln_lat_lng{latitude = 90.0, longitude = 540.0})
	testing.expect(t, err == nil)
	testing.expect_value(t, inside.lat, 90.0)
	testing.expect_value(t, inside.lon, 540.0)
	for c in ([?][2]f64{{90.5, 0.0}, {math.nan_f64(), 0.0}, {0.0, math.inf_f64(1)}}) {
		_, err = lat_lng(mln_lat_lng{latitude = c[0], longitude = c[1]})
		if !testing.expect(t, err != nil) {
			return
		}
		testing.expect(t, strings.contains(err.message, "within [-90, 90]"), err.message)
	}
}

@(test)
geo__tests__bounds_run_from_southwest_to_northeast :: proc(t: ^testing.T) {
	testkit.begin(t)
	corner :: proc(latitude, longitude: f64) -> mln_lat_lng {
		return mln_lat_lng{latitude = latitude, longitude = longitude}
	}
	bounds, err := lat_lng_bounds(mln_lat_lng_bounds{southwest = corner(-1.0, -2.0), northeast = corner(3.0, 4.0)})
	testing.expect(t, err == nil)
	testing.expect_value(t, from_lat_lng_bounds(bounds).northeast.longitude, 4.0)
	inverted := mln_lat_lng_bounds {
		southwest = corner(3.0, -2.0),
		northeast = corner(-1.0, 4.0),
	}
	_, err = lat_lng_bounds(inverted)
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect(t, strings.contains(err.message, "southwest"))
}

@(test)
geo__tests__a_geometry_is_one_geojson_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	line, err := geo_geometry(`{"type":"LineString","coordinates":[[1,2],[3,4]]}`, "geometry")
	defer geo_types.geometry_destroy(&line)
	testing.expect(t, err == nil)
	points, ok := line.(geo_types.Line_String(f64))
	testing.expect(t, ok && len(points.coords) == 2)
	Case :: struct {
		json:     string,
		expected: string,
	}
	for c in ([?]Case{{"", "geometry must not be empty"}, {`{"type":"Point"`, "geometry is not valid JSON"}, {`{"type":"Feature","geometry":null,"properties":{}}`, "geometry must contain one GeoJSON Geometry"}}) {
		_, case_err := geo_geometry(c.json, "geometry")
		if !testing.expect(t, case_err != nil) {
			return
		}
		testing.expect(t, strings.has_prefix(case_err.message, c.expected), case_err.message)
	}
}

@(test)
geo__tests__arrays_may_be_null_only_when_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	none, err := lat_lngs(nil, 0)
	defer delete(none)
	testing.expect(t, err == nil)
	testing.expect_value(t, len(none), 0)
	_, err = lat_lngs(nil, 1)
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "coordinates must not be null")
	points := [?]mln_screen_point{{x = 1.0, y = 2.0}, {x = math.nan_f64(), y = 0.0}}
	one, one_err := screen_points(&points[0], 1)
	defer delete(one, context.allocator)
	testing.expect(t, one_err == nil)
	if testing.expect_value(t, len(one), 1) {
		testing.expect_value(t, one[0], mln_engine.Screen_Coordinate{1.0, 2.0})
	}
	_, err = screen_points(&points[0], 2)
	testing.expect(t, err != nil)
	_, err = screen_points(nil, 2)
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "points must not be null")
}

@(test)
geo__tests__insets_are_finite_and_not_negative :: proc(t: ^testing.T) {
	testkit.begin(t)
	insets := mln_edge_insets {
		top    = 1.0,
		left   = 2.0,
		bottom = 3.0,
		right  = 4.0,
	}
	got, err := edge_insets(insets, "padding")
	testing.expect(t, err == nil)
	testing.expect_value(t, from_edge_insets(got).right, 4.0)
	negative := insets
	negative.left = -1.0
	_, err = edge_insets(negative, "padding")
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect(t, strings.has_prefix(err.message, "padding values"))
	infinite := insets
	infinite.top = math.inf_f64(1)
	_, err = edge_insets(infinite, "padding")
	testing.expect(t, err != nil)
}

@(test)
geo__tests__tile_ids_stay_within_their_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	tile, err := canonical_tile_id(mln_canonical_tile_id{z = 32, x = max(u32), y = 0}, "tile")
	testing.expect(t, err == nil)
	testing.expect_value(t, tile.z, 32)
	testing.expect_value(t, tile.x, max(u32))
	_, err = canonical_tile_id(mln_canonical_tile_id{z = 33, x = 0, y = 0}, "tile")
	testing.expect(t, err != nil)
	_, err = canonical_tile_id(mln_canonical_tile_id{z = max(u32), x = 0, y = 0}, "tile")
	testing.expect(t, err != nil)
	_, outside := canonical_tile_id(mln_canonical_tile_id{z = 1, x = 2, y = 0}, "tile_id")
	if !testing.expect(t, outside != nil) {
		return
	}
	testing.expect_value(t, outside.message, "tile_id: tile coordinates (2, 0) out of range for zoom 1")
}

// The whole texts of a geometry's faults, which name what is wrong and where.
@(test)
port__geo__a_bad_geometry_says_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:     string,
		expected: string,
	}
	cases := [?]Case {
		{`{"type":"Point"`, "shape is not valid JSON: EOF while parsing an object at line 1 column 15"},
		{`{"type":"Point","coordinates":[1,2]} x`, "shape is not valid JSON: trailing characters at line 1 column 38"},
		{`{"type":"FeatureCollection","features":[]}`, "shape must contain one GeoJSON Geometry"},
	}
	for c in cases {
		_, err := geo_geometry(c.json, "shape")
		if !testing.expect(t, err != nil) {
			return
		}
		testing.expect_value(t, error_status(err), mln_status.INVALID_ARGUMENT)
		testing.expect_value(t, err.message, c.expected)
	}
	for json in ([?]string{`{"type":"Nothing"}`, `{"type":"Point","coordinates":"x"}`, `{"type":"Point","coordinates":[1]}`}) {
		_, err := geo_geometry(json, "shape")
		if !testing.expect(t, err != nil) {
			return
		}
		testing.expect(t, strings.has_prefix(err.message, "shape is invalid: "), err.message)
	}
}

// Each member goes to the one of its name, both ways, and a focus names its
// owner.
@(test)
port__geo__points_insets_and_focuses_keep_their_members :: proc(t: ^testing.T) {
	testkit.begin(t)
	point, err := screen_point(mln_screen_point{x = 1.0, y = -2.0})
	testing.expect(t, err == nil)
	testing.expect_value(t, from_screen_point(point), mln_screen_point{x = 1.0, y = -2.0})
	_, err = screen_point(mln_screen_point{x = 0.0, y = math.inf_f64(-1)})
	if !testing.expect(t, err != nil) {
		return
	}
	testing.expect_value(t, err.message, "screen point values must be finite")

	insets := mln_edge_insets {
		top    = 1.0,
		left   = 2.0,
		bottom = 3.0,
		right  = 4.0,
	}
	got, insets_err := edge_insets(insets, "padding")
	testing.expect(t, insets_err == nil)
	testing.expect_value(t, got, mln_engine.Edge_Insets{top = 1.0, left = 2.0, bottom = 3.0, right = 4.0})
	testing.expect_value(t, from_edge_insets(got), insets)

	center, focus_err := focus(mln_focus{x = 0.25, y = 1.0}, "camera")
	testing.expect(t, focus_err == nil)
	testing.expect_value(t, from_focus(center), mln_focus{x = 0.25, y = 1.0})
	for bad in ([?]mln_focus{{x = 1.5, y = 0.0}, {x = 0.0, y = -0.5}, {x = math.nan_f64(), y = 0.0}}) {
		_, focus_err = focus(bad, "camera")
		if !testing.expect(t, focus_err != nil) {
			return
		}
		testing.expect_value(t, focus_err.message, "camera focus must be within 0 and 1")
	}

	corner := mln_lat_lng {
		latitude  = 1.0,
		longitude = 2.0,
	}
	bounds, bounds_err := lat_lng_bounds(mln_lat_lng_bounds{southwest = corner, northeast = corner})
	testing.expect(t, bounds_err == nil, "bounds may be a point")
	testing.expect_value(t, from_lat_lng_bounds(bounds), mln_lat_lng_bounds{southwest = corner, northeast = corner})
	east := mln_lat_lng {
		latitude  = 1.0,
		longitude = 1.0,
	}
	_, bounds_err = lat_lng_bounds(mln_lat_lng_bounds{southwest = corner, northeast = east})
	testing.expect(t, bounds_err != nil, "a southwest corner east of the other")

	_, tile_err := canonical_tile_id(mln_canonical_tile_id{z = 256, x = 0, y = 0}, "tile_id")
	if !testing.expect(t, tile_err != nil) {
		return
	}
	testing.expect_value(t, tile_err.message, "tile_id.z 256 exceeds maximum 32")
}
