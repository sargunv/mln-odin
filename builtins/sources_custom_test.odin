#+test
#+private file
package mln_builtins

import "core:math/linalg"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"

// `tile_features` takes it over.
box_from_the_host :: proc(t: ^testing.T, loc := #caller_location) -> geojson.Geo_Json {
	parsed, err := geojson.geo_json_from_str(
		`{"type": "FeatureCollection", "features": [{"type": "Feature", "properties": {},
            "geometry": {"type": "Polygon", "coordinates": [[[0, 20], [20, 20], [20, 40], [0, 40], [0, 20]]]}}]}`,
	)
	if !testing.expectf(t, err == nil, "GeoJSON: %v", err, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	return parsed
}

box_corners :: proc(t: ^testing.T, features: ^Tile_Features, loc := #caller_location) -> [2][2]i16 {
	if !testing.expectf(t, len(features) == 1, "one feature: %v", features^, loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	geometry, ok := &features[0].geometry.?
	if !testing.expect(t, ok, "a polygon", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	polygon, is_polygon := &geometry.(geo_types.Polygon(i16))
	if !testing.expect(t, is_polygon, "a polygon", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	ring := polygon.exterior.coords[:]
	if !testing.expect(t, len(ring) > 0, "a ring", loc = loc) {
		testing.fail_now(t, loc = loc)
	}
	low, high := ring[0], ring[0]
	for c_ in ring[1:] {
		low = linalg.min(low, c_)
		high = linalg.max(high, c_)
	}
	return {low, high}
}

@(test)
sources__custom__tests__the_hosts_geojson_is_cut_in_the_world_square_of_a_registered_projection :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	identity := mln_style.world_mapping_make(support.arc_create(mln_style.crs_identity(), mln_style.crs_destroy))
	defer mln_style.world_mapping_destroy(&identity)
	root := mln_style.canonical_tile_id_make(0, 0, 0)
	options := GEOMETRY_OPTIONS_DEFAULT

	{
		tile := tile_features(box_from_the_host(t), root, &options, 512, &identity)
		defer tile_features_destroy(&tile)
		testing.expect_value(t, box_corners(t, &tile), [2][2]i16{{4096, 2276}, {5006, 3186}})
	}
	{
		mercator: mln_style.World_Mapping
		tile := tile_features(box_from_the_host(t), root, &options, 512, &mercator)
		defer tile_features_destroy(&tile)
		testing.expect_value(t, box_corners(t, &tile), [2][2]i16{{4096, 3101}, {4551, 3631}})
	}
}

@(test)
sources__custom__tests__style_json_overrides_validate_and_override_defaults :: proc(t: ^testing.T) {
	testkit.begin(t)
	defaults := CUSTOM_OPTIONS_DEFAULT
	defer custom_options_destroy(&defaults)
	defaults.grid.attribution = strings.clone("Default")
	resolved, err := custom_options_resolve(
		&defaults,
		.Geometry,
		`{"type":"custom","minzoom":2,"maxzoom":10,"tileSize":256,"scheme":"tms","bounds":[-10,-20,30,40],"attribution":"Override","buffer":64,"tolerance":0.5,"clip":true,"wrap":true,"extra_param":42}`,
	)
	defer custom_options_destroy(&resolved)
	if !testing.expectf(t, err == nil, "resolved: %v", err) do return
	testing.expect_value(t, resolved.grid.zoom_range, mln_style.Range(u8){min = 2, max = 10})
	testing.expect_value(t, resolved.grid.tile_size, 256)
	testing.expect_value(t, resolved.grid.scheme, mln_style.Scheme.Tms)
	testing.expect(t, resolved.grid.bounds != nil)
	testing.expect_value(t, resolved.grid.attribution, Maybe(string)("Override"))
	testing.expect_value(t, resolved.geometry.buffer, 64)
	testing.expect_value(t, resolved.geometry.tolerance, 0.5)
	testing.expect(t, resolved.geometry.clip)
	testing.expect(t, resolved.geometry.wrap)

	// Malformed values are rejected with clear errors.
	malformed := [?]string {
		`{"minzoom":10,"maxzoom":4}`,
		`{"tileSize":300}`,
		`{"scheme":"bogus"}`,
		`{"bounds":[1,2,3]}`,
		`{"bounds":[10,10,-10,-10]}`,
		`{"encoding":"invalid"}`,
		`{"tileSize":256,"buffer":70000}`,
		`{"tolerance":-1}`,
		`{"clip":"yes"}`,
		`{"wrap":1}`,
	}
	for json_ in malformed {
		accepted, refused := custom_options_resolve(&defaults, .Geometry, json_)
		defer custom_options_destroy(&accepted)
		testing.expect(t, refused != nil, json_)
	}

	custom_dem, dem_err := custom_options_resolve(
		&defaults,
		.Raster_Dem,
		`{"encoding":"custom","redFactor":6553.6,"greenFactor":25.6,"blueFactor":0.1,"baseShift":10000}`,
	)
	defer custom_options_destroy(&custom_dem)
	if !testing.expectf(t, dem_err == nil, "resolved: %v", dem_err) do return
	testing.expect_value(
		t,
		custom_dem.grid.dem_encoding,
		mln_style.Raster_Encoding(
			mln_style.Raster_Encoding_Custom {
				red_factor = 6553.6,
				green_factor = 25.6,
				blue_factor = 0.1,
				base_shift = 10000.0,
			},
		),
	)
}

// Each member that `custom_options_resolve` refuses, with the reason it gives.
@(test)
port__sources__custom__malformed_members_name_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		kind:   mln_style.Source_Kind,
		json:   string,
		reason: string,
	}
	cases := [?]Case {
		{.Geometry, `[]`, "source options must be a JSON object"},
		{.Geometry, `{"minzoom":"2"}`, "invalid minzoom"},
		{.Geometry, `{"minzoom":2.5}`, "min_zoom must be an integer within [0, 32]"},
		{.Geometry, `{"maxzoom":33}`, "max_zoom must be an integer within [0, 32]"},
		{.Geometry, `{"maxzoom":-1}`, "max_zoom must be an integer within [0, 32]"},
		{.Geometry, `{"tileSize":256.5}`, "invalid tileSize"},
		{.Geometry, `{"tileSize":-256}`, "invalid tileSize"},
		{.Geometry, `{"scheme":"bogus"}`, "expected xyz or tms tile scheme"},
		{.Geometry, `{"bounds":[1,2,3]}`, "bounds must be an array of 4 numbers"},
		{.Geometry, `{"bounds":[1,2,3,"4"]}`, "bounds must be an array of 4 numbers"},
		{.Geometry, `{"bounds":[10,0,-10,10]}`, "bounds southwest must be less than or equal to northeast"},
		{.Geometry, `{"bounds":[0,10,10,-10]}`, "bounds southwest must be less than or equal to northeast"},
		{.Geometry, `{"attribution":"a\u0000b"}`, "attribution must not contain NUL bytes"},
		{.Raster_Dem, `{"encoding":"invalid"}`, "expected mapbox, terrarium, or custom encoding"},
		{.Raster_Dem, `{"encoding":"custom","blueFactor":"1"}`, "invalid blueFactor"},
		{.Geometry, `{"tileSize":256,"buffer":2048}`, "buffer must be at most 2047 for a tile_size of 256"},
		{.Geometry, `{"buffer":4096}`, "buffer must be at most 4095 for a tile_size of 512"},
		// A raster source checks the buffer that its JSON names.
		{.Raster, `{"buffer":4096}`, "buffer must be at most 4095 for a tile_size of 512"},
		{.Raster, `{"tolerance":-0.5}`, "tolerance must be finite and non-negative"},
	}
	defaults := CUSTOM_OPTIONS_DEFAULT
	defer custom_options_destroy(&defaults)
	for c in cases {
		accepted, refused := custom_options_resolve(&defaults, c.kind, c.json)
		defer custom_options_destroy(&accepted)
		testing.expectf(t, refused == c.reason, "%s: %v", c.json, refused)
	}

	// The largest buffer, no buffer to check, and factors by default.
	{
		options, err := custom_options_resolve(&defaults, .Geometry, `{"tileSize":256,"buffer":2047}`)
		defer custom_options_destroy(&options)
		testing.expectf(t, err == nil, "%v", err)
	}
	defaults.geometry.buffer = 4096
	{
		options, err := custom_options_resolve(&defaults, .Raster, `{"encoding":"custom","redFactor":2}`)
		defer custom_options_destroy(&options)
		testing.expectf(t, err == nil, "%v", err)
		expected := mln_style.Raster_Encoding_Custom{2, 1, 1, 0}
		testing.expect_value(t, options.grid.dem_encoding, mln_style.Raster_Encoding(expected))
	}
	testing.expect(t, custom_options_validate(&defaults, .Raster) == nil)
	testing.expect(t, custom_options_validate(&defaults, .Geometry) != nil)
}

@(test)
port__sources__custom__an_empty_attribution_removes_the_default :: proc(t: ^testing.T) {
	testkit.begin(t)
	defaults := CUSTOM_OPTIONS_DEFAULT
	defer custom_options_destroy(&defaults)
	defaults.grid.attribution = strings.clone("Default")
	kept, kept_err := custom_options_resolve(&defaults, .Geometry, `{}`)
	defer custom_options_destroy(&kept)
	testing.expectf(t, kept_err == nil, "%v", kept_err)
	testing.expect_value(t, kept.grid.attribution, Maybe(string)("Default"))
	removed, removed_err := custom_options_resolve(&defaults, .Geometry, `{"attribution":""}`)
	defer custom_options_destroy(&removed)
	testing.expectf(t, removed_err == nil, "%v", removed_err)
	testing.expect_value(t, removed.grid.attribution, nil)
}

// The text of the error with which the Metal backend's device fails on a
// machine that has none.
NO_METAL_DEVICE :: "No Metal device"

has_metal_device :: proc() -> bool {
	device, err := mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	if err != nil {
		return err.message != NO_METAL_DEVICE
	}
	mln_engine.target_device_destroy(&device)
	return true
}

// Gives `response` to the one tile of a map whose layer draws a custom source of
// `kind`. Returns the error of `deliver`, in temp memory, and how many features
// of the source layer "points" the source then shows.
delivered :: proc(
	t: ^testing.T,
	kind: mln_style.Source_Kind,
	response: Response,
	loc := #caller_location,
) -> (
	refused: string,
	features: int,
) {
	builder := mln_engine.registry_builder_make()
	defer mln_engine.registry_builder_destroy(&builder)
	registered := register_builtins(&builder)
	testing.expect(t, registered == nil, "built-ins", loc = loc)
	type, err := mln_engine.tile_source_type_register(&builder, "custom", kind)
	defer mln_engine.tile_source_type_destroy(&type)
	testing.expect(t, err == nil, "source type", loc = loc)
	registry_ := mln_engine.registry_builder_build(builder)
	builder = {}
	pool := mln_engine.pool_local()
	defer mln_engine.pool_destroy(&pool)
	stub := mln_engine.stub_file_source_create(.Manual)
	ctx := mln_engine.context_with_pool_and_file_source(registry_, mln_engine.pool_clone(&pool), &stub.file_source)
	defer mln_engine.context_destroy(&ctx)
	map_: mln_engine.Map
	map_, err = mln_engine.context_create_map(&ctx, mln_engine.MAP_OPTIONS_DEFAULT)
	defer mln_engine.map_destroy(&map_)
	testing.expect(t, err == nil, "map", loc = loc)
	device: mln_engine.Target_Device
	device, err = mln_engine.target_device_with_backend(.Metal, mln_engine.DEVICE_OPTIONS_DEFAULT)
	testing.expect(t, err == nil, "device", loc = loc)
	err = mln_engine.map_set_target(&map_, mln_engine.Map_Target_Offscreen{size = {64, 64}, device = device})
	testing.expect(t, err == nil, "target", loc = loc)
	testing.expect(t, mln_engine.map_set_style_json(&map_, `{"version":8,"sources":{},"layers":[]}`) == nil, loc = loc)

	requests := make([dynamic]mln_engine.Tile_Request)
	defer {
		support.destroy_list(&requests, mln_engine.tile_request_destroy)
	}
	source, invalidator, source_err := mln_engine.tile_source_type_source(
		&type,
		"custom",
		mln_engine.TILE_SOURCE_OPTIONS_DEFAULT,
		{
			call = proc(env: rawptr, request: mln_engine.Tile_Request) {
				append((^[dynamic]mln_engine.Tile_Request)(env), request)
			},
			env = &requests,
		},
	)
	support.arc_release(invalidator)
	testing.expect(t, source_err == nil, "source", loc = loc)
	testing.expect(t, mln_engine.map_add_source(&map_, source) == nil, "added", loc = loc)
	layer := `{"id":"l","type":"circle","source":"custom","source-layer":"points"}`
	if kind == .Raster {
		layer = `{"id":"l","type":"raster","source":"custom"}`
	}
	testing.expect(t, mln_engine.map_add_style_layer_json(&map_, layer, nil) == nil, "layer", loc = loc)
	frames :: proc(t: ^testing.T, map_: ^mln_engine.Map, pool: ^mln_engine.Pool, loc := #caller_location) {
		for _ in 0 ..< 4 {
			result, err := mln_engine.map_render(map_, .Force)
			testing.expectf(t, err == nil, "render: %v", err, loc = loc)
			mln_engine.frame_result_destroy(&result)
			mln_engine.pool_run_all(pool)
		}
	}
	frames(t, &map_, &pool, loc)
	if !testing.expect_value(t, len(requests), 1, loc) do return

	options := CUSTOM_OPTIONS_DEFAULT
	defer custom_options_destroy(&options)
	request := pop(&requests)
	if delivered_err := deliver(request, kind, &options, response, {}); delivered_err != nil {
		testing.expect_value(t, delivered_err.kind, mln_style.Error_Kind.Invalid_Argument, loc)
		refused = strings.clone(delivered_err.message, context.temp_allocator)
	}
	frames(t, &map_, &pool, loc)
	// Nothing answered leaves the tile waiting: it asks once.
	testing.expect_value(t, len(requests), 0, loc)

	layers := make([dynamic]string)
	append(&layers, strings.clone("points"))
	query := mln_engine.source_query_options_make(layers, nil)
	defer mln_engine.source_query_options_destroy(&query)
	found, query_err := mln_engine.map_query_source_features(&map_, "custom", &query)
	testing.expectf(t, query_err == nil, "query: %v", query_err, loc = loc)
	defer delete(found)
	support.destroy_all(found[:], mln_engine.tile_feature_destroy)
	return refused, len(found)
}

// A provider's bytes show in a source of their kind, and those of another kind,
// or that hold no tile, are refused with a reason.
@(test)
port__sources__custom__a_source_takes_only_tiles_of_its_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	// One layer "points" of one point.
	mvt := [?]u8 {
		0x1a,
		0x1a,
		0x78,
		2,
		0x0a,
		6,
		'p',
		'o',
		'i',
		'n',
		't',
		's',
		0x12,
		11,
		0x08,
		1,
		0x18,
		1,
		0x22,
		5,
		0x09,
		0x80,
		0x20,
		0x80,
		0x20,
		0x28,
		0x80,
		0x20,
	}
	mvt[1] = u8(len(mvt) - 2)
	Case :: struct {
		kind:     mln_style.Source_Kind,
		response: Response,
		refused:  string,
		features: int,
	}
	MISMATCH :: "tile format does not match source kind"
	cases := [?]Case {
		{.Geometry, Response_Mvt(mvt[:]), "", 1},
		{.Geometry, Response_Mvt{}, "", 0},
		{.Geometry, Response_Mlt{}, "", 0},
		{.Geometry, Response_Empty{}, "", 0},
		{.Geometry, Response_Image(mvt[:]), MISMATCH, 0},
		{.Geometry, Response_Image{}, "image bytes must not be empty", 0},
		{.Geometry, "", "GeoJSON data must not be empty", 0},
		{.Geometry, `{"type":"FeatureCollection","features":[]}`, "", 0},
		{.Geometry, `{"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[0,0]}}`, "", 1},
		{.Geometry, `{"type":"Point","coordinates":[0,0]}`, "", 1},
		{.Raster, Response_Empty{}, "", 0},
		{.Raster, Response_Mvt(mvt[:]), MISMATCH, 0},
		{.Raster, Response_Mlt{}, MISMATCH, 0},
		{.Raster, "{}", MISMATCH, 0},
		{.Raster, Response_Image{}, "image bytes must not be empty", 0},
	}
	for c in cases {
		refused, features := delivered(t, c.kind, c.response)
		testing.expectf(t, refused == c.refused, "%v of %v: %q", c.response, c.kind, refused)
		testing.expectf(t, features == c.features, "%v of %v: %d features", c.response, c.kind, features)
	}
	not_json, _ := delivered(t, .Geometry, "{")
	testing.expect(t, strings.has_prefix(not_json, "GeoJSON data is not valid JSON: "), not_json)
	not_geojson, _ := delivered(t, .Geometry, `{"type":"Bogus"}`)
	testing.expect(t, strings.has_prefix(not_geojson, "GeoJSON data is invalid: "), not_geojson)
}
