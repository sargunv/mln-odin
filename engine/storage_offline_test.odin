#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// A valid location; the test fails otherwise.
lat_lng :: proc(t: ^testing.T, lat, lon: f64, loc := #caller_location) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lon)
	testing.expect(t, err == nil, loc = loc)
	return location
}

// The caller owns the definition.
pyramid :: proc(t: ^testing.T, max_zoom: f64, loc := #caller_location) -> Offline_Region_Definition {
	bounds := mln_style.lat_lng_bounds_hull(lat_lng(t, 37.6609, -122.5744, loc), lat_lng(t, 37.8271, -122.3204, loc))
	definition, err := offline_tile_pyramid_region_definition_make(
		"https://example.com/style",
		bounds,
		0.0,
		max_zoom,
		1.0,
		true,
	)
	testing.expect(t, err == nil, loc = loc)
	return definition
}

// The caller owns the definition.
point :: proc(t: ^testing.T, max_zoom: f64, loc := #caller_location) -> Offline_Region_Definition {
	point := geo_types.Geometry(f64)(geo_types.point_make(f64(-122.5744), f64(37.6609)))
	definition, err := offline_geometry_region_definition_make(
		"https://example.com/style",
		point,
		0.0,
		max_zoom,
		2.0,
		false,
	)
	testing.expect(t, err == nil, loc = loc)
	return definition
}

// A definition encodes as JSON, which decodes to it again. An infinite
// max zoom is left out.
@(test)
storage__offline__tests__a_definition_encodes_as_json_and_decodes_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		definition: Offline_Region_Definition,
		json_:      string,
	}
	cases := [?]Case {
		{
			pyramid(t, 20.0),
			`{"style_url":"https://example.com/style","min_zoom":0.0,"max_zoom":20.0,"pixel_ratio":1.0,"include_ideographs":true,"bounds":[37.6609,-122.5744,37.8271,-122.3204]}`,
		},
		{
			point(t, 2.0),
			`{"style_url":"https://example.com/style","min_zoom":0.0,"max_zoom":2.0,"pixel_ratio":2.0,"include_ideographs":false,"geometry":{"type":"Point","coordinates":[-122.5744,37.6609]}}`,
		},
		{
			point(t, math.INF_F64),
			`{"style_url":"https://example.com/style","min_zoom":0.0,"pixel_ratio":2.0,"include_ideographs":false,"geometry":{"type":"Point","coordinates":[-122.5744,37.6609]}}`,
		},
	}
	for &c in cases {
		defer offline_region_definition_destroy(&c.definition)
		encoded := encode_offline_region_definition(&c.definition)
		defer delete(encoded)
		testing.expect_value(t, encoded, c.json_)
		decoded, err := decode_offline_region_definition(transmute([]u8)c.json_)
		defer offline_region_definition_destroy(&decoded)
		testing.expectf(t, err == nil, "%s", c.json_)
		testing.expectf(t, offline_region_definition_equal(&c.definition, &decoded), "%s", c.json_)
	}
}

@(test)
storage__offline__tests__a_malformed_definition_fails_to_decode :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?]string {
		"",
		"{}",
		"[]",
		`{"style_url":"s","min_zoom":"0","pixel_ratio":1.0,"bounds":[1.0,2.0,3.0,4.0]}`,
		`{"style_url":"s","min_zoom":0.0,"bounds":[1.0,2.0,3.0,4.0]}`,
		`{"style_url":"s","min_zoom":0.0,"pixel_ratio":1.0}`,
		`{"style_url":"s","min_zoom":0.0,"pixel_ratio":1.0,"geometry":null}`,
		`{"style_url":"s","min_zoom":0.0,"pixel_ratio":1.0,"bounds":[1.0,2.0,3.0]}`,
		`{"style_url":"s","min_zoom":0.0,"pixel_ratio":1.0,"bounds":[1.0,2.0,3.0,"4"]}`,
		`{"style_url":"s","min_zoom":0.0,"pixel_ratio":1.0,"bounds":[1.0,2.0,3.0,4.0],"include_ideographs":1}`,
	}
	for malformed in cases {
		definition, err := decode_offline_region_definition(transmute([]u8)malformed)
		defer offline_region_definition_destroy(&definition)
		if testing.expectf(t, err != nil, "decoded: %s", malformed) {
			testing.expectf(t, err.message == "Malformed offline region definition", "%q: %s", err.message, malformed)
		}
	}
}

// The max zoom and whether to include ideographs default to infinity
// and true, and numbers may be integers.
@(test)
storage__offline__tests__a_definition_decodes_with_defaults_and_integers :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		text := `{"style_url":"s","min_zoom":1.0,"pixel_ratio":1.0,"bounds":[1.0,2.0,3.0,4.0]}`
		decoded, err := decode_offline_region_definition(transmute([]u8)text)
		defer offline_region_definition_destroy(&decoded)
		testing.expect(t, err == nil)
		testing.expect_value(t, offline_region_definition_max_zoom(&decoded), math.INF_F64)
		testing.expect_value(t, offline_region_definition_include_ideographs(&decoded), true)
	}

	text := `{"style_url":"s","min_zoom":0,"max_zoom":14,"pixel_ratio":2,"bounds":[1,2,3,4]}`
	decoded, err := decode_offline_region_definition(transmute([]u8)text)
	defer offline_region_definition_destroy(&decoded)
	testing.expect(t, err == nil)
	testing.expect_value(t, offline_region_definition_min_zoom(&decoded), 0.0)
	testing.expect_value(t, offline_region_definition_max_zoom(&decoded), 14.0)
	testing.expect_value(t, offline_region_definition_pixel_ratio(&decoded), 2.0)
	region, ok := &decoded.(Offline_Tile_Pyramid_Region_Definition)
	if !testing.expect(t, ok, "a tile pyramid") {
		return
	}
	testing.expect_value(t, region.bounds.sw.lat, 1.0)
	testing.expect_value(t, region.bounds.sw.lon, 2.0)
	testing.expect_value(t, region.bounds.ne.lat, 3.0)
	testing.expect_value(t, region.bounds.ne.lon, 4.0)
}

// A clone of a region owns its memory and equals the original until either
// changes; destroying a region twice does nothing more.
@(test)
port__storage__offline__a_region_clone_owns_its_memory :: proc(t: ^testing.T) {
	testkit.begin(t)
	for definition in ([]Offline_Region_Definition{pyramid(t, 20.0), point(t, 2.0)}) {
		region := Offline_Region {
			id         = 7,
			definition = definition,
			metadata   = make(Offline_Region_Metadata),
			allocator  = context.allocator,
		}
		append(&region.metadata, 1, 2, 3)
		clone := offline_region_clone(&region)
		testing.expect(t, offline_region_equal(&region, &clone))
		append(&clone.metadata, 4)
		testing.expect(t, !offline_region_equal(&region, &clone))
		offline_region_destroy(&region)
		offline_region_destroy(&region)
		testing.expect_value(t, offline_region_definition_style_url(&clone.definition), "https://example.com/style")
		offline_region_destroy(&clone)
	}
}

// A constructor that fails frees the geometry that it was given.
@(test)
port__storage__offline__an_invalid_definition_frees_its_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		min_zoom, max_zoom: f64,
		pixel_ratio:        f32,
		message:            string,
	}
	for c in ([]Case{{-1, 2, 1, "offline region zoom range is invalid"}, {3, 2, 1, "offline region zoom range is invalid"}, {0, math.nan_f64(), 1, "offline region zoom range is invalid"}, {0, 2, -1, "offline region pixel ratio is invalid"}, {0, 2, math.INF_F32, "offline region pixel ratio is invalid"}}) {
		line := geo_types.line_string_from_iter([][2]f64{{1, 2}, {3, 4}})
		definition, err := offline_geometry_region_definition_make(
			"https://example.com/style",
			line,
			c.min_zoom,
			c.max_zoom,
			c.pixel_ratio,
			false,
		)
		defer offline_geometry_region_definition_destroy(&definition)
		if testing.expect(t, err != nil) {
			testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_Argument)
			testing.expect_value(t, err.message, c.message)
		}
	}
}

Counting_Observer :: struct {
	using arc:               support.Arc,
	offline_region_observer: Offline_Region_Observer,
	destroyed:               ^int, // Borrowed: valid during the test.
}

@(rodata)
counting_observer_vtable := Offline_Region_Observer_VTable{}

// An observer without procs ignores what it is told, and is destroyed with its
// last reference.
@(test)
port__storage__offline__an_observer_defaults_to_ignoring_its_calls :: proc(t: ^testing.T) {
	testkit.begin(t)
	destroyed := 0
	self := support.arc_create(Counting_Observer{destroyed = &destroyed}, proc(self: ^Counting_Observer) {
		self.destroyed^ += 1
	})
	self.offline_region_observer = {
		owner  = &self.arc,
		vtable = &counting_observer_vtable,
	}
	observer := &self.offline_region_observer
	again := offline_region_observer_retain(observer)
	testing.expect(t, again == observer)
	offline_region_observer_status_changed(observer, {})
	offline_region_observer_response_error(observer, resource_error_make(.Other, "ignored"))
	offline_region_observer_release(observer)
	testing.expect_value(t, destroyed, 0)
	offline_region_observer_release(again)
	testing.expect_value(t, destroyed, 1)
	offline_region_observer_release(nil)
	testing.expect(t, offline_region_observer_retain(nil) == nil)
}

// What decoding pins: defaults and limits, the last of two members of a name,
// and the text of each error. The expected texts are the oracle's.
@(test)
port__storage__offline__definitions_decode_as_rust_decodes_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json_: string,
		// The definition encoded again, or the error's kind and text.
		want:  string,
	}
	cases := [?]Case {
		{
			`{"style_url":"s","min_zoom":2,"max_zoom":2,"pixel_ratio":1,"bounds":[1,2,3,4]}`,
			`{"style_url":"s","min_zoom":2.0,"max_zoom":2.0,"pixel_ratio":1.0,"include_ideographs":true,"bounds":[1.0,2.0,3.0,4.0]}`,
		},
		{
			`{"style_url":"s","min_zoom":-1,"max_zoom":2,"pixel_ratio":1,"bounds":[1,2,3,4]}`,
			"Invalid_Argument offline region zoom range is invalid",
		},
		{
			`{"style_url":"s","min_zoom":3,"max_zoom":2,"pixel_ratio":1,"bounds":[1,2,3,4]}`,
			"Invalid_Argument offline region zoom range is invalid",
		},
		// Past `f32`, the pixel ratio is infinite.
		{
			`{"style_url":"s","min_zoom":0,"max_zoom":2,"pixel_ratio":1e39,"bounds":[1,2,3,4]}`,
			"Invalid_Argument offline region pixel ratio is invalid",
		},
		{
			`{"style_url":"s","min_zoom":0,"max_zoom":null,"pixel_ratio":1,"bounds":[1,2,3,4]}`,
			"Failed Malformed offline region definition",
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"include_ideographs":null,"bounds":[1,2,3,4]}`,
			"Failed Malformed offline region definition",
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"bounds":[91,2,3,4]}`,
			"Invalid_Argument latitude must be between -90 and 90",
		},
		// `bounds` decides over `geometry`, and its corners may come in any order.
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"bounds":[3,400,1,-4],"geometry":{"type":"Point","coordinates":[1,2]}}`,
			`{"style_url":"s","min_zoom":0.0,"pixel_ratio":1.0,"include_ideographs":true,"bounds":[1.0,-4.0,3.0,400.0]}`,
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"bounds":null,"geometry":{"type":"Point","coordinates":[1,2]}}`,
			"Failed Malformed offline region definition",
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"geometry":{"type":"Nope","coordinates":[1,2]}}`,
			"Failed Error while deserializing GeoJSON: unknown variant `Nope`, expected one of `Point`, `LineString`, `Polygon`, `MultiPoint`, `MultiLineString`, `MultiPolygon`, `GeometryCollection`",
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"geometry":{"type":"Point","coordinates":[1]}}`,
			"Failed Error while deserializing GeoJSON: A position must contain two or more elements, but got `1`",
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"geometry":{"type":"LineString","coordinates":[[1,2],[3]]}}`,
			"Failed A position must contain two or more elements, but got `1`",
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":-1,"geometry":{"type":"Point","coordinates":[1,2]}}`,
			"Invalid_Argument offline region pixel ratio is invalid",
		},
		{
			`{"style_url":"a","style_url":"b","min_zoom":0.1,"max_zoom":1e2,"pixel_ratio":1.1,"include_ideographs":false,"geometry":{"type":"GeometryCollection","geometries":[{"type":"Polygon","coordinates":[[[0,0],[1,0],[1,1],[0,0]],[[0.1,0.1],[0.2,0.1],[0.2,0.2],[0.1,0.1]]]},{"type":"MultiPoint","coordinates":[[1,2,3],[3,4]]},{"type":"MultiLineString","coordinates":[[[0,0],[1,1]]]}],"bbox":[0,0,1,1]}}`,
			`{"style_url":"b","min_zoom":0.1,"max_zoom":100.0,"pixel_ratio":1.100000023841858,"include_ideographs":false,"geometry":{"type":"GeometryCollection","geometries":[{"type":"Polygon","coordinates":[[[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,0.0]],[[0.1,0.1],[0.2,0.1],[0.2,0.2],[0.1,0.1]]]},{"type":"MultiPoint","coordinates":[[1.0,2.0],[3.0,4.0]]},{"type":"MultiLineString","coordinates":[[[0.0,0.0],[1.0,1.0]]]}]}}`,
		},
		{
			`{"style_url":"s","min_zoom":0,"pixel_ratio":1,"bounds":[1,2,3,4]} x`,
			"Failed Malformed offline region definition",
		},
	}
	for c in cases {
		definition, err := decode_offline_region_definition(transmute([]u8)c.json_)
		defer offline_region_definition_destroy(&definition)
		got: string
		if err != nil {
			got = fmt.tprintf("%v %s", err.kind, err.message)
		} else {
			got = encode_offline_region_definition(&definition, context.temp_allocator)
		}
		testing.expectf(t, got == c.want, "%s: %s", c.json_, got)
	}
}

// A download is complete with as many resources as it requires, or more.
@(test)
port__storage__offline__a_status_is_complete_with_the_required_resources :: proc(t: ^testing.T) {
	testkit.begin(t)
	for completed in u64(0) ..= 2 {
		status := Offline_Region_Status {
			completed_resource_count = completed,
			required_resource_count  = 1,
		}
		testing.expectf(t, offline_region_status_complete(&status) == (completed >= 1), "%d", completed)
	}
}
