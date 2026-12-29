#+test
#+private file
package mln_facade_tests_integration

// The features that queries find: rendered features at a point, and a source's
// features, through filters, global state and zoom, in the style's projection.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Rendered queries of the layers `ids`. Takes ownership of `filter`; free the
// result with `mln_engine.rendered_query_options_destroy`.
@(require_results)
in_layers :: proc(ids: []string, filter: Maybe(mln_style.Filter)) -> mln_rs.Rendered_Query_Options {
	return mln_engine.rendered_query_options_make(owned_strings(ids), filter)
}

// Where `map_` draws `lat_lng` as of its last command.
@(require_results)
pixel :: proc(map_: ^Still_Map, lat_lng: mln_style.Lat_Lng) -> mln_engine.Screen_Coordinate {
	lat_lng := lat_lng
	return mln_engine.map_pixel_for_lat_lng(&map_.map_, &lat_lng).point
}

// The alpha of `image` at `point`.
@(require_results)
alpha_at :: proc(image: ^mln_style.Premultiplied_Image, point: mln_engine.Screen_Coordinate) -> u8 {
	x, y := support.saturating_cast(u32, point.x), support.saturating_cast(u32, point.y)
	return image.data[4 * int(y * image.size.width + x) + 3]
}

// A still map of `test/fixtures/api/query_style.json`, with its
// "test-icon" image, drawn once: four icons at 0, 0 from the GeoJSON
// sources "source1" to "source4", whose layers are "layer1" to "layer4". Free
// it with `still_map_destroy`.
@(require_results)
query_map :: proc() -> Still_Map {
	map_ := still_map_still()
	still_map_load_json(&map_, read_file("test/fixtures/api/query_style.json"))
	icon, err := mln_style.style_image_make(
		strings.clone("test-icon"),
		decode_image("test/fixtures/sprites/default_marker.png"),
		1.0,
		false,
		nil,
		nil,
		nil,
		nil,
		nil,
	)
	expect_ok(err)
	expect_ok(mln_engine.map_set_style_image(&map_.map_, icon))
	image_destroy(still_map_render(&map_))
	return map_
}

set_global_state :: proc(map_: ^Still_Map, name: string, value: string) {
	json_ := serde_json.to_string(serde_json.Value(value), context.temp_allocator)
	expect_ok(mln_engine.map_set_global_state_property(&map_.map_, name, json_))
}

// How many features are drawn at `point`. Takes ownership of `options`.
@(require_results)
count_at :: proc(
	map_: ^Still_Map,
	point: mln_engine.Screen_Coordinate,
	options: mln_rs.Rendered_Query_Options,
	loc := #caller_location,
) -> int {
	options := options
	defer mln_engine.rendered_query_options_destroy(&options)
	features := still_map_query_point(map_, point.x, point.y, &options, loc = loc)
	defer tile_features_destroy(&features)
	return len(features)
}

// How many features the source has. Takes ownership of `options`.
@(require_results)
count_in_source :: proc(
	map_: ^Still_Map,
	source_id: string,
	options: mln_rs.Source_Query_Options,
	loc := #caller_location,
) -> int {
	options := options
	defer mln_engine.source_query_options_destroy(&options)
	features := still_map_query_source(map_, source_id, &options, loc = loc)
	defer tile_features_destroy(&features)
	return len(features)
}

@(test)
queries__cluster_queries_follow_the_last_render_attempt_even_after_a_style_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sources": {"points": {"type": "geojson", "cluster": true, "clusterMaxZoom": 0,
            "data": {"type": "FeatureCollection", "features": [
                {"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[0,0]}},
                {"type":"Feature","properties":{},"geometry":{"type":"Point","coordinates":[1,0]}}
            ]}}},
        "layers": [{"id":"dots","type":"circle","source":"points"}]
    }`,
	)
	sources, sources_err := mln_engine.map_rendered_sources(&map_.map_)
	expect_ok(sources_err)
	testing.expect(t, sources == nil)
	image_destroy(still_map_render(&map_))
	id: u32
	{
		options: mln_rs.Source_Query_Options
		features := still_map_query_source(&map_, "points", &options)
		defer tile_features_destroy(&features)
		if !testing.expect(t, len(features) > 0, "no features") do return
		value, ok := mln_style.sorted_map_get(&features[0].properties, "cluster_id")
		if !testing.expectf(t, ok, "no cluster in %v", features) do return
		number_, is_uint := value.(u64)
		if !testing.expectf(t, is_uint, "no cluster in %v", features) do return
		if !testing.expect(t, number_ <= u64(max(u32))) do return
		id = u32(number_)
	}

	page := mln_rs.Page {
		offset = 1,
		limit  = 2,
	}
	features_destroy :: proc(features: mln_rs.Features) {
		for &feature in features {
			mln_style.feature_destroy(&feature)
		}
		delete(features)
	}
	check_cluster :: proc(t: ^testing.T, map_: ^Still_Map, id: u32, page: mln_rs.Page, loc := #caller_location) {
		children, children_err := mln_builtins.map_cluster_children(&map_.map_, "points", id)
		defer features_destroy(children)
		expect_ok(children_err, loc)
		testing.expect_value(t, len(children), 2, loc)
		leaves, leaves_err := mln_builtins.map_cluster_leaves(&map_.map_, "points", id, page)
		defer features_destroy(leaves)
		expect_ok(leaves_err, loc)
		testing.expect_value(t, len(leaves), 1, loc)
		zoom, zoom_err := mln_builtins.map_cluster_expansion_zoom(&map_.map_, "points", id)
		expect_ok(zoom_err, loc)
		testing.expect_value(t, zoom, 1, loc)
	}
	check_cluster(t, &map_, id, page)

	still_map_load_json(&map_, EMPTY_STYLE)
	check_cluster(t, &map_, id, page)

	image_destroy(still_map_render(&map_))
	children, children_err := mln_builtins.map_cluster_children(&map_.map_, "points", id)
	defer features_destroy(children)
	testing.expect(t, children_err != nil && children_err.kind == .Not_Found)
	leaves, leaves_err := mln_builtins.map_cluster_leaves(&map_.map_, "points", id, page)
	defer features_destroy(leaves)
	testing.expect(t, leaves_err != nil && leaves_err.kind == .Not_Found)
	_, zoom_err := mln_builtins.map_cluster_expansion_zoom(&map_.map_, "points", id)
	testing.expect(t, zoom_err != nil && zoom_err.kind == .Not_Found)
}

// A still image with nothing to place finds no symbols: the icons of the
// image before it are gone from its queries.
@(test)
queries__a_still_image_with_nothing_to_place_finds_nothing_placed :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := query_map()
	defer still_map_destroy(&map_)
	center := pixel(&map_, ll(0.0, 0.0))
	testing.expect_value(t, count_at(&map_, center, {}), 4)

	// Far from the sources' one point, so no tile in view has a symbol.
	still_map_jump(&map_, {center = ll(40.0, 90.0), zoom = 6.0})
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, count_at(&map_, center, {}), 0)
}

// A change of the global state that a layer's filter reads lays the layer
// out again.
@(test)
queries__a_global_state_change_lays_out_a_layer_whose_filter_reads_it_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := query_map()
	defer still_map_destroy(&map_)
	filter := `["==", ["get", "key1"], ["global-state", "filterValue"]]`
	expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "layer4", "filter", filter))
	point := pixel(&map_, ll(0.0, 0.0))

	set_global_state(&map_, "filterValue", "value1")
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, count_at(&map_, point, in_layers({"layer4"}, nil)), 1)

	set_global_state(&map_, "filterValue", "other")
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, count_at(&map_, point, in_layers({"layer4"}, nil)), 0)

	set_global_state(&map_, "filterValue", "value1")
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, count_at(&map_, point, in_layers({"layer4"}, nil)), 1)
}

// A query's filter reads the style's global state.
@(test)
queries__a_query_filter_reads_the_global_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := query_map()
	defer still_map_destroy(&map_)
	filter := still_map_filter(&map_, `["==", ["get", "key1"], ["global-state", "queryValue"]]`)
	defer mln_style.filter_destroy(&filter)
	point := pixel(&map_, ll(0.0, 0.0))
	rendered :: proc(filter: ^mln_style.Filter) -> mln_rs.Rendered_Query_Options {
		return in_layers({"layer4"}, mln_style.filter_clone(filter))
	}
	source :: proc(filter: ^mln_style.Filter) -> mln_rs.Source_Query_Options {
		return mln_engine.source_query_options_make(nil, mln_style.filter_clone(filter))
	}

	set_global_state(&map_, "queryValue", "value1")
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, count_at(&map_, point, rendered(&filter)), 1)
	testing.expect_value(t, count_in_source(&map_, "source4", source(&filter)), 1)

	set_global_state(&map_, "queryValue", "other")
	image_destroy(still_map_render(&map_))
	testing.expect_value(t, count_at(&map_, point, rendered(&filter)), 0)
	testing.expect_value(t, count_in_source(&map_, "source4", source(&filter)), 0)
}

// A rendered query evaluates a paint property that interpolates a
// feature's values by zoom at the camera's zoom, as the map draws it, not
// at the tile's.
@(test)
queries__a_rendered_query_evaluates_paint_at_the_cameras_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	// (property, inside, outside)
	Case :: struct {
		property:        string,
		inside, outside: f64,
	}
	cases := [4]Case {
		{"line-width", 8.0, 14.0},
		{"line-gap-width", 14.0, 20.0},
		{"circle-radius", 15.0, 26.0},
		{"circle-stroke-width", 24.0, 32.0},
	}

	map_ := still_map_still()
	defer still_map_destroy(&map_)
	// Fractional zooms below and above the default GeoJSON maxzoom, 18.
	for zoom in ([2]f64{16.5, 20.5}) {
		for case_ in cases {
			property := case_.property
			circle := strings.has_prefix(property, "circle-")
			geometry :=
				`{"type":"Point","coordinates":[1.003,1]}` if circle else `{"type":"LineString","coordinates":[[0.993,1],[1.013,1]]}`
			paint := `"line-width":6,`
			if property == "circle-stroke-width" {
				paint = `"circle-radius":6,`
			} else if circle || property == "line-width" {
				paint = ""
			}
			layer_type := "circle" if circle else "line"
			lower_zoom := support.saturating_cast(i32, zoom)
			upper_zoom := support.saturating_cast(i32, zoom) + 1
			style := fmt.aprintf(
				`{{"version":8,"sources":{{"source":{{"type":"geojson","data":{{
                    "type":"Feature","properties":{{"small":4,"large":40}},"geometry":%s
                }}}}}},"layers":[{{"id":"layer","type":"%s","source":"source","paint":{{%s
                    "%s":["interpolate",["linear"],["zoom"],%d,["get","small"],
                    %d,["get","large"]]}}}}]}}`,
				geometry,
				layer_type,
				paint,
				property,
				lower_zoom,
				upper_zoom,
			)
			defer delete(style)
			still_map_load_json(&map_, style)
			still_map_jump(&map_, {center = ll(1.0, 1.003), zoom = zoom})
			image := still_map_render(&map_)
			defer mln_style.bitmap_image_destroy(&image)
			center := pixel(&map_, ll(1.0, 1.003))
			inside := mln_engine.Screen_Coordinate{center.x, center.y + case_.inside}
			outside := mln_engine.Screen_Coordinate{center.x, center.y + case_.outside}

			// At the camera's zoom the value is 22; at the tile's it is 4.
			// The painted pixels agree with the queries, away from
			// antialiased edges.
			testing.expectf(t, alpha_at(&image, inside) > 0, "%s at zoom %v", property, zoom)
			testing.expectf(t, alpha_at(&image, outside) == 0, "%s at zoom %v", property, zoom)
			found_inside := count_at(&map_, inside, in_layers({"layer"}, nil))
			testing.expectf(t, found_inside == 1, "%s at zoom %v: %d", property, zoom, found_inside)
			found_outside := count_at(&map_, outside, in_layers({"layer"}, nil))
			testing.expectf(t, found_outside == 0, "%s at zoom %v: %d", property, zoom, found_outside)
		}
	}
}

// Layer filters and query filters see the zoom of the tile that a feature
// is laid out in, the integer zoom of an overscaled tile, for symbols
// (through the collision index) and circles (through the geometry index).
@(test)
queries__filters_see_the_zoom_of_an_overscaled_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	for camera_zoom in ([2]f64{16.5, 20.5}) {
		map_ := query_map()
		defer still_map_destroy(&map_)
		// Away from tile boundaries, so source queries return one copy.
		pt, pt_err := mln_rs.parse_geojson(`{"type": "Point", "coordinates": [1.003, 1.003]}`)
		expect_ok(pt_err)
		expect_ok(mln_builtins.map_set_geojson_source_data(&map_.map_, "source1", pt))
		expect_ok(
			mln_engine.map_add_style_layer_json(
				&map_.map_,
				`{"id": "circle_layer", "type": "circle", "source": "source1"}`,
				nil,
			),
		)
		tile_zoom := support.saturating_cast(i32, camera_zoom)
		equal_json := fmt.aprintf(`["==", ["zoom"], %d]`, tile_zoom)
		defer delete(equal_json)
		lower_zoom := still_map_filter(&map_, fmt.tprintf(`["<", ["zoom"], %d]`, tile_zoom))
		defer mln_style.filter_destroy(&lower_zoom)
		higher_zoom := still_map_filter(&map_, fmt.tprintf(`[">", ["zoom"], %d]`, tile_zoom))
		defer mln_style.filter_destroy(&higher_zoom)

		layer_ids := [2]string{"layer1", "circle_layer"}
		for layer_id in layer_ids {
			expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, layer_id, "filter", equal_json))
		}
		equal_zoom := still_map_filter(&map_, equal_json)
		defer mln_style.filter_destroy(&equal_zoom)
		still_map_jump(&map_, {center = ll(1.003, 1.003), zoom = camera_zoom})
		image_destroy(still_map_render(&map_))
		point := pixel(&map_, ll(1.003, 1.003))
		for layer_id in layer_ids {
			unfiltered := count_at(&map_, point, in_layers({layer_id}, nil))
			testing.expectf(t, unfiltered == 1, "%s at zoom %v: %d", layer_id, camera_zoom, unfiltered)
			equal := count_at(&map_, point, in_layers({layer_id}, mln_style.filter_clone(&equal_zoom)))
			testing.expectf(t, equal == 1, "%s at zoom %v: %d", layer_id, camera_zoom, equal)
			// Neither the canonical zoom of an overscaled tile nor the
			// camera's fractional zoom.
			lower := count_at(&map_, point, in_layers({layer_id}, mln_style.filter_clone(&lower_zoom)))
			testing.expectf(t, lower == 0, "%s at zoom %v: %d", layer_id, camera_zoom, lower)
			higher := count_at(&map_, point, in_layers({layer_id}, mln_style.filter_clone(&higher_zoom)))
			testing.expectf(t, higher == 0, "%s at zoom %v: %d", layer_id, camera_zoom, higher)
		}
		options := mln_engine.source_query_options_make(nil, mln_style.filter_clone(&equal_zoom))
		in_source := count_in_source(&map_, "source1", options)
		testing.expectf(t, in_source == 1, "zoom %v: %d", camera_zoom, in_source)
	}
}

// One MVT tile with two layers, "points" and "labels", each holding one
// point feature at the tile's center: ID 1 in "points" and ID 2 in
// "labels".
//
// odinfmt: disable
TWO_LAYER_TILE :: [56]u8 {
	0x1a, 0x1a, 0x78, 0x02, 0x0a, 0x06, 'p', 'o', 'i', 'n', 't', 's', 0x12, 0x0b, 0x08, 0x01, 0x18, 0x01, 0x22,
	0x05, 0x09, 0x80, 0x20, 0x80, 0x20, 0x28, 0x80, 0x20, 0x1a, 0x1a, 0x78, 0x02, 0x0a, 0x06, 'l', 'a', 'b', 'e',
	'l', 's', 0x12, 0x0b, 0x08, 0x02, 0x18, 0x01, 0x22, 0x05, 0x09, 0x80, 0x20, 0x80, 0x20, 0x28, 0x80, 0x20,
}
// odinfmt: enable

// The bytes of `TWO_LAYER_TILE`: a strong reference.
@(require_results)
two_layer_tile :: proc() -> mln_engine.Data {
	bytes_ := TWO_LAYER_TILE
	return mln_wire.shared_bytes_create(slice.clone_to_dynamic(bytes_[:]))
}

// Source queries filter a source's features, need the source layers of a
// vector source, read those they name, whether a layer draws them or not,
// and find nothing in a raster source.
@(test)
queries__a_source_query_reads_the_source_layers_it_names :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	{
		map_ := query_map()
		defer still_map_destroy(&map_)
		query :: proc(map_: ^Still_Map, source: string, filter: Maybe(string)) -> int {
			parsed: Maybe(mln_style.Filter)
			if json_, ok := filter.?; ok {
				parsed = still_map_filter(map_, json_)
			}
			return count_in_source(map_, source, mln_engine.source_query_options_make(nil, parsed))
		}
		// A GeoJSON source needs no source layers.
		testing.expect_value(t, query(&map_, "source3", nil), 1)
		// A vector source does.
		testing.expect_value(t, query(&map_, "source5", nil), 0)
		// A raster source has no features.
		testing.expect_value(t, query(&map_, "source6", nil), 0)
		testing.expect_value(t, query(&map_, "source4", `["==", ["get", "key1"], "value1"]`), 1)
		testing.expect_value(t, query(&map_, "source4", `["!=", ["id"], "feature1"]`), 0)
		testing.expect_value(t, query(&map_, "source4", `[">", ["number", ["get", "key2"]], 1]`), 1)
	}

	map_ := still_map_still()
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, serving(two_layer_tile()))
	defer support.arc_release(requests)
	still_map_load_json(
		&map_,
		`{
          "version": 8,
          "sources": { "tiles": { "type": "vector", "tiles": ["http://example.com/{z}/{x}/{y}.pbf"], "maxzoom": 0 } },
          "layers": [{ "id": "dots", "type": "circle", "source": "tiles", "source-layer": "points" }]
        }`,
	)
	image_destroy(still_map_render(&map_))

	// A feature's ID and source layer.
	Hit :: struct {
		id:           u64,
		source_layer: string,
	}
	// Checks the hits of a query of `source_layers`, sorted.
	expect_hits :: proc(
		t: ^testing.T,
		map_: ^Still_Map,
		source_layers: []string,
		filter: Maybe(string),
		expected: []Hit,
		loc := #caller_location,
	) {
		parsed: Maybe(mln_style.Filter)
		if json_, ok := filter.?; ok {
			parsed = still_map_filter(map_, json_)
		}
		options := mln_engine.source_query_options_make(owned_strings(source_layers), parsed)
		defer mln_engine.source_query_options_destroy(&options)
		features := still_map_query_source(map_, "tiles", &options)
		defer tile_features_destroy(&features)
		hits := make([dynamic]Hit)
		defer delete(hits)
		for feature in features {
			testing.expect_value(t, feature.layer, "", loc)
			id, ok := feature.id.(u64)
			testing.expectf(t, ok, "feature ID: %v", feature.id, loc = loc)
			append(&hits, Hit{id, feature.source_layer})
		}
		slice.sort_by(hits[:], proc(a, b: Hit) -> bool {
			return a.id < b.id if a.id != b.id else a.source_layer < b.source_layer
		})
		testing.expectf(t, slice.equal(hits[:], expected), "%v, expected %v", hits, expected, loc = loc)
	}
	expect_hits(t, &map_, {"labels"}, nil, {{2, "labels"}})
	expect_hits(t, &map_, {"points", "labels"}, nil, {{1, "points"}, {2, "labels"}})
	expect_hits(t, &map_, {"points", "labels"}, `["==", ["id"], 1]`, {{1, "points"}})
}

// A source query gives a vector tile's features the locations of the
// style's projection. The identity's tile 1/1/0 spans lng 0..90 and lat
// 0..90, so the point at its center is at 45° E, 45° N, where Web Mercator
// would put it at 90° E, 66.5° N.
@(test)
queries__a_source_query_locates_features_in_the_styles_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	requests := serve(&map_.context_, {
		call = proc(env: rawptr, resource: ^mln_engine.Resource) -> mln_engine.Response {
			if resource.url == "http://example.com/1/1/0.pbf" {
				return mln_engine.response_ok(two_layer_tile())
			}
			return mln_engine.response_no_content()
		},
	})
	defer support.arc_release(requests)
	still_map_load_json(
		&map_,
		`{
          "version": 8,
          "center": [45, 45],
          "zoom": 1,
          "projection": {"type": "identity"},
          "sources": { "tiles": { "type": "vector", "tiles": ["http://example.com/{z}/{x}/{y}.pbf"], "maxzoom": 1 } },
          "layers": [{ "id": "dots", "type": "circle", "source": "tiles", "source-layer": "points" }]
        }`,
	)
	image_destroy(still_map_render(&map_))

	options := mln_engine.source_query_options_make(owned_strings({"points"}), nil)
	defer mln_engine.source_query_options_destroy(&options)
	features := still_map_query_source(&map_, "tiles", &options)
	defer tile_features_destroy(&features)
	if !testing.expectf(t, len(features) == 1, "%v", features) do return
	geometry, ok := features[0].geometry.?
	if !testing.expectf(t, ok, "a point: %v", features[0]) do return
	point, is_point := geometry.(geo_types.Point(f64))
	if !testing.expectf(t, is_point, "a point: %v", features[0]) do return
	testkit.expect_abs_diff_eq(t, point.coord.x, 45.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, point.coord.y, 45.0, epsilon = 1e-9)
}

// A layer that moves to another source is found where that source's
// features are, and no longer where its first source's are, whichever way
// it moves.
a_layer_moved_to_another_source_is_found_in_that_source_only :: proc(t: ^testing.T, added_again: bool) {
	if !testkit.require_metal(t, has_metal_device()) do return
	point :: proc(lng: f64) -> string {
		return fmt.tprintf(
			`{{"type":"geojson","data":{{"type":"Feature","properties":{{}},"geometry":{{"type":"Point","coordinates":[%s,0]}}}}}}`,
			number(lng),
		)
	}
	map_ := still_map_still()
	defer still_map_destroy(&map_)
	still_map_load_json(
		&map_,
		fmt.tprintf(
			`{{"version":8,"sources":{{"one":%s,"two":%s}},"layers":[
            {{"id":"stays","type":"circle","source":"one"}},
            {{"id":"moves","type":"circle","source":"one"}}]}}`,
			point(0.0),
			point(40.0),
		),
	)
	image_destroy(still_map_render(&map_))
	if added_again {
		expect_ok(mln_engine.map_remove_style_layer(&map_.map_, "moves"))
		expect_ok(
			mln_engine.map_add_style_layer_json(&map_.map_, `{"id":"moves","type":"circle","source":"two"}`, nil),
		)
	} else {
		expect_ok(mln_engine.map_set_style_layer_property(&map_.map_, "moves", "source", `"two"`))
	}
	image_destroy(still_map_render(&map_))

	// Checks the layer and the source of each feature at a longitude: one.
	expect_found :: proc(t: ^testing.T, map_: ^Still_Map, lng: f64, layer, source: string, loc := #caller_location) {
		at := pixel(map_, ll(0.0, lng))
		options: mln_rs.Rendered_Query_Options
		features := still_map_query_point(map_, at.x, at.y, &options)
		defer tile_features_destroy(&features)
		testing.expectf(
			t,
			len(features) == 1 && features[0].layer == layer && features[0].source == source,
			"%v",
			features,
			loc = loc,
		)
	}
	expect_found(t, &map_, 0.0, "stays", "one")
	expect_found(t, &map_, 40.0, "moves", "two")
}

@(test)
queries__a_layer_moved_to_another_source_is_found_in_that_source_only__case_1_by_its_source_property :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_layer_moved_to_another_source_is_found_in_that_source_only(t, false)
}

@(test)
queries__a_layer_moved_to_another_source_is_found_in_that_source_only__case_2_removed_and_added_again :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_layer_moved_to_another_source_is_found_in_that_source_only(t, true)
}
