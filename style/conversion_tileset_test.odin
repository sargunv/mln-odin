#+test
#+private file
package mln_style

import "core:fmt"
import "core:strings"
import "core:testing"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// Returns memory from `context.allocator`; free it with
// `partial_tileset_destroy`. The error lives in temp memory.
convert :: proc(json_: string, tiles: Source_Kind) -> (tileset: Partial_Tileset, err: Maybe(string)) {
	value := parse_json(json_)
	defer serde_json.value_destroy(&value)
	convertible := convertible_from_t(&value)
	return convert_tileset(&convertible, tiles)
}

hull :: proc(south, west, north, east: f64) -> Lat_Lng_Bounds {
	southwest, southwest_err := lat_lng_make(south, west)
	assert(southwest_err == nil)
	northeast, northeast_err := lat_lng_make(north, east)
	assert(northeast_err == nil)
	return lat_lng_bounds_hull(southwest, northeast)
}

@(test)
conversion__tileset__tests__a_tileset_reads_the_members_it_has :: proc(t: ^testing.T) {
	testkit.begin(t)
	converted, err := convert(
		`{"tiles": ["http://mytiles"], "scheme": "tms", "minzoom": 1, "maxzoom": 2, "attribution": "mapbox",
            "bounds": [-180, -73, -120, 73], "sparse": true}`,
		.Geometry,
	)
	defer partial_tileset_destroy(&converted)
	tiles := make([dynamic]string, 0, 1)
	append(&tiles, strings.clone("http://mytiles"))
	expected := Partial_Tileset {
		tiles       = tiles,
		scheme      = Scheme.Tms,
		min_zoom    = u8(1),
		max_zoom    = u8(2),
		attribution = strings.clone("mapbox"),
		bounds      = hull(-73.0, -180.0, 73.0, -120.0),
		sparse      = true,
		allocator   = context.allocator,
	}
	defer partial_tileset_destroy(&expected)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, partial_tileset_equal(&expected, &converted))
	// Every member is optional.
	empty, empty_err := convert("{}", .Geometry)
	defer partial_tileset_destroy(&empty)
	default_ := Partial_Tileset {
		allocator = context.allocator,
	}
	testing.expectf(t, empty_err == nil, "%v", empty_err)
	testing.expect(t, partial_tileset_equal(&default_, &empty))
}

@(test)
conversion__tileset__tests__bounds_are_clamped_to_the_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:     string,
		expected: Lat_Lng_Bounds,
	}
	cases := [?]Case {
		{"[-180, -90, 180, 90]", hull(-90.0, -180.0, 90.0, 180.0)},
		{"[0, 0, 0, 0]", hull(0.0, 0.0, 0.0, 0.0)},
		{"[-181.0000005, -90.000000006, 180.00000000000006, 91]", hull(-90.0, -180.0, 90.0, 180.0)},
	}
	for &c in cases {
		converted, err := convert(fmt.tprintf(`{{"bounds": %s}}`, c.json), .Geometry)
		defer partial_tileset_destroy(&converted)
		bounds, has_bounds := converted.bounds.?
		testing.expectf(t, err == nil && has_bounds && lat_lng_bounds_equal(&bounds, &c.expected), "%s", c.json)
	}
}

// Each source kind has its own encodings, and a custom raster-dem encoding
// takes its factors, with the spec's defaults.
@(test)
conversion__tileset__tests__the_encoding_depends_on_the_source_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	raster :: proc(encoding: Raster_Encoding) -> Partial_Tileset {
		return Partial_Tileset{raster_encoding = encoding}
	}
	vector :: proc(encoding: Vector_Encoding) -> Partial_Tileset {
		return Partial_Tileset{vector_encoding = encoding}
	}
	custom :: proc(red_factor, green_factor, blue_factor, base_shift: f32) -> Partial_Tileset {
		return raster(
			Raster_Encoding_Custom {
				red_factor = red_factor,
				green_factor = green_factor,
				blue_factor = blue_factor,
				base_shift = base_shift,
			},
		)
	}
	Case :: struct {
		json:     string,
		kind:     Source_Kind,
		expected: Partial_Tileset,
	}
	cases := [?]Case {
		{`{"encoding": "terrarium"}`, .Raster_Dem, raster(Raster_Encoding_Terrarium{})},
		{`{"encoding": "mapbox"}`, .Raster_Dem, raster(Raster_Encoding_Mapbox{})},
		{`{"encoding": "custom"}`, .Raster_Dem, custom(1.0, 1.0, 1.0, 0.0)},
		{
			`{"encoding": "custom", "redFactor": 0, "greenFactor": 25.6, "blueFactor": 0.1, "baseShift": 3446.4}`,
			.Raster_Dem,
			custom(0.0, 25.6, 0.1, 3446.4),
		},
		// The factors belong to a custom encoding only.
		{`{"encoding": "terrarium", "redFactor": 2}`, .Raster_Dem, raster(Raster_Encoding_Terrarium{})},
		{`{"encoding": "mvt"}`, .Geometry, vector(.Mapbox)},
		{`{"encoding": "mlt"}`, .Geometry, vector(.Mlt)},
		// A raster source has no encoding to read.
		{`{"encoding": "mlt"}`, .Raster, Partial_Tileset{}},
	}
	for &c in cases {
		converted, err := convert(c.json, c.kind)
		defer partial_tileset_destroy(&converted)
		testing.expectf(t, err == nil && partial_tileset_equal(&c.expected, &converted), "%s for %v", c.json, c.kind)
	}
}

@(test)
conversion__tileset__tests__an_invalid_member_names_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		json:  string,
		kind:  Source_Kind,
		error: string,
	}
	cases := [?]Case {
		{`{"tiles": "should not be a string"}`, .Geometry, "invalid tiles"},
		{`{"bounds": [73, -180, -73, -120]}`, .Geometry, "invalid bounds"},
		{`{"bounds": [-120]}`, .Geometry, "invalid bounds"},
		{`{"bounds": "should not be a string"}`, .Geometry, "invalid bounds"},
		{`{"maxzoom": "high"}`, .Raster_Dem, "invalid maxzoom"},
		{`{"minzoom": -1}`, .Raster_Dem, "invalid minzoom"},
		{`{"maxzoom": 300}`, .Raster_Dem, "invalid maxzoom"},
		{`{"encoding": "custom", "baseShift": "1"}`, .Raster_Dem, "invalid baseShift"},
		{`{"encoding": "this isn't a valid encoding"}`, .Raster_Dem, "invalid encoding"},
		{`{"encoding": "mlt"}`, .Raster_Dem, "invalid encoding"},
		{`{"encoding": "terrarium"}`, .Geometry, "invalid encoding"},
	}
	for c in cases {
		converted_tileset, err := convert(c.json, c.kind)
		defer partial_tileset_destroy(&converted_tileset)
		converted, is_err := err.?
		if !testing.expectf(t, is_err, "%s", c.json) {
			continue
		}
		testing.expectf(t, strings.has_prefix(converted, c.error), "%s: %s", c.json, converted)
	}
}
