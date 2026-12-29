#+test
#+private file
package mln_engine

// The map's sources, and the loads of their descriptions.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geojson "mln:third_party/geojson"
import mln_wire "mln:wire"

EMPTY_GEOJSON_SOURCE :: `{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}`

// A map over `file_source` whose style has no sources, and whose
// background work runs when the test runs its pool. Borrows `file_source`: the
// map takes a reference of its own. Free the map with `map_destroy`.
map_over :: proc(file_source: ^Stub_File_Source) -> Map {
	pool_ := pool_local()
	defer pool_destroy(&pool_)
	map_, err := map_with_file_source(
		&support.arc_clone(file_source).file_source,
		MAP_OPTIONS_DEFAULT,
		registry(),
		&pool_,
	)
	fmt.assertf(err == nil, "map: %v", err)
	map_tests_hold_clock(&map_)
	map_load_style_json(&map_, `{"version":8,"sources":{},"layers":[]}`)
	return map_
}

// A `map_over` a file source that answers nothing.
loaded_map :: proc() -> Map {
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	return map_over(file_source)
}

no_tileset :: proc() -> mln_style.Partial_Tileset {
	return {allocator = context.allocator}
}

// Give it to a map, or free it with `mln_style.source_destroy`.
vector_source :: proc(id: string) -> mln_style.Source {
	return mln_style.tileset_vector_source(id, strings.clone("mptiler://tiles/contours"), no_tileset())
}

// Borrows the ids from the map's style; the list is in temp memory.
record_ids :: proc(map_: ^Map) -> []string {
	ids := make([dynamic]string, context.temp_allocator)
	it := mln_style.source_list_iter(map_.style.style.sources)
	for source in mln_style.source_list_iter_next(&it) {
		append(&ids, mln_style.source_id(source))
	}
	return ids[:]
}

// As `record_ids`.
listed_ids :: proc(map_: ^Map) -> []string {
	ids := make([dynamic]string, context.temp_allocator)
	it := map_sources(map_)
	for source in map_sources_next(&it) {
		append(&ids, mln_style.source_id(source))
	}
	return ids[:]
}

expect_ids :: proc(t: ^testing.T, ids, expected: []string, loc := #caller_location) {
	testing.expectf(t, slice.equal(ids, expected), "%v, not %v", ids, expected, loc = loc)
}

// Fails the test `t` with the error, if there is one.
unwrap :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.fail_now(t, err.message, loc)
	}
}

// `err`, or the end of the test `t` when there is none.
expect_err :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	message := "an error",
	loc := #caller_location,
) -> mln_style.Error {
	if err == nil {
		testing.fail_now(t, message, loc)
	}
	return err
}

// Takes ownership of `edit`.
apply :: proc(t: ^testing.T, map_: ^Map, edit: mln_style.Edit, loc := #caller_location) {
	unwrap(t, mln_style.style_apply(map_edit_style(map_).style, edit), loc)
}

// Destroys the source that it removes.
removes_source :: proc(map_: ^Map, id: string) -> bool {
	source, removed := map_remove_source(map_, id)
	defer mln_style.source_destroy(&source)
	return removed
}

// A source that a layer draws stays.
@(test)
map__tests__style_sources__a_source_in_use_is_not_removed :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := loaded_map()
	defer map_destroy(&map_)
	unwrap(t, map_add_source(&map_, vector_source("sourceId")))
	layer, layer_err := mln_style.layer_make(map_.style.style.registry, "line", "layerId", "sourceId")
	unwrap(t, layer_err)
	apply(t, &map_, mln_style.Edit_Add_Layer{layer = layer, before = nil})

	testing.expect(t, !removes_source(&map_, "sourceId"))
	testing.expect(t, map_source(&map_, "sourceId") != nil)
	expect_ids(t, record_ids(&map_), {"sourceId"})
}

// Sources list in the order the style gives them, not by id: a loaded
// style's in the order of its document, then those added after in the order
// they were added.
@(test)
map__tests__style_sources__sources_are_listed_in_the_order_they_were_added :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := loaded_map()
	defer map_destroy(&map_)
	map_load_style_json(
		&map_,
		`{"version":8,"sources":{"c":` + EMPTY_GEOJSON_SOURCE + `,"b":` + EMPTY_GEOJSON_SOURCE + `},"layers":[]}`,
	)
	updates := map_update_generation(&map_)
	unwrap(t, map_add_source(&map_, vector_source("a")))
	testing.expect(t, map_update_generation(&map_) > updates)
	expect_ids(t, listed_ids(&map_), {"c", "b", "a"})
	expect_ids(t, record_ids(&map_), {"c", "b", "a"})

	testing.expect(t, removes_source(&map_, "b"))
	expect_ids(t, record_ids(&map_), {"c", "a"})
	testing.expect(t, map_source(&map_, "b") == nil)
}

@(test)
map__tests__style_sources__a_source_id_is_taken_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := loaded_map()
	defer map_destroy(&map_)
	unwrap(t, map_add_source(&map_, vector_source("sourceId")))
	error := expect_err(t, map_add_source(&map_, vector_source("sourceId")), "a taken id")
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Already_Exists)

	unwrap(t, map_add_source_json(&map_, "owned-source", EMPTY_GEOJSON_SOURCE))
	owned := map_source(&map_, "owned-source")
	if owned == nil {
		testing.fail_now(t, "the source")
	}
	testing.expect_value(t, mln_style.source_id(owned), "owned-source")
	error = expect_err(t, map_add_source_json(&map_, "owned-source", EMPTY_GEOJSON_SOURCE), "a taken id")
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Already_Exists)
	testing.expect_value(t, error.message, `source "owned-source" already exists`)
}

@(test)
map__tests__style_sources__malformed_sources_are_invalid_arguments :: proc(t: ^testing.T) {
	testkit.begin(t)
	map_ := loaded_map()
	defer map_destroy(&map_)
	error := expect_err(t, map_add_source_json(&map_, "unknown-type", `{"type":"no-such-source-type"}`))
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_Argument)
	testing.expect(t, strings.has_prefix(error.message, `style source "unknown-type": `), error.message)
	error = expect_err(t, map_add_source_json(&map_, "truncated", `{"type":`))
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_Argument)
	testing.expect(t, strings.has_prefix(error.message, `style source "truncated" is not valid JSON`), error.message)
	testing.expect_value(t, len(listed_ids(&map_)), 0)
}

@(test)
map__tests__style_sources__a_source_json_needs_a_loaded_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	file_source := stub_file_source_create(.Manual)
	map_ := test_map(&file_source.file_source, MAP_OPTIONS_DEFAULT)
	defer map_destroy(&map_)
	error := expect_err(t, map_add_source_json(&map_, "points", EMPTY_GEOJSON_SOURCE))
	testing.expect_value(t, error.kind, mln_style.Error_Kind.Invalid_State)
	testing.expect_value(t, error.message, "style is not loaded")
}

// Description loads.

run_once :: proc(run_loop: ^Queue(struct {})) {
	state: struct{}
	queue_run_once(run_loop, &state)
}

// Runs `map_`'s pool and `run_loop`, and handles `map_`'s reports, until
// `done` holds. The map's work all runs on this thread, there. No caller's
// `done` captures anything, so it is a plain proc.
run_until :: proc(map_: ^Map, run_loop: ^Queue(struct {}), done: proc(map_: ^Map) -> bool) {
	for {
		map_process_events(map_)
		if done(map_) {
			return
		}
		pool_run_all(&map_.pool)
		run_once(run_loop)
	}
}

has_no_reports :: proc(map_: ^Map) -> bool {
	return !map_has_reports(map_)
}

// Copies `data`.
data_response :: proc(data: []u8) -> Response {
	return response_ok(mln_wire.shared_bytes_create(slice.clone_to_dynamic(data)))
}

// A `FeatureCollection` of `count` points at 0, 0. In temp memory.
geojson_points :: proc(count: int) -> string {
	feature :: `{"type": "Feature", "properties": {}, "geometry": {"type": "Point", "coordinates": [0, 0]}}`
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"type": "FeatureCollection", "features": [`)
	for i in 0 ..< count {
		if i > 0 {
			strings.write_byte(&b, ',')
		}
		strings.write_string(&b, feature)
	}
	strings.write_string(&b, `]}`)
	return strings.to_string(b)
}

respond_one_point :: proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
	return data_response(transmute([]u8)geojson_points(1))
}

// The number of features in tile 0/0/0 of the data of `map_`'s GeoJSON
// source `id`.
feature_count :: proc(map_: ^Map, id: string) -> int {
	source := map_source(map_, id)
	if source == nil {
		return 0
	}
	data := geojson_data(source)
	if data == nil {
		return 0
	}
	tile := test_geo_json_tile(data, mln_style.canonical_tile_id_make(0, 0, 0))
	defer support.arc_release(tile)
	return len(tile.geo_json_features)
}

set_geojson_url :: proc(t: ^testing.T, map_: ^Map, id: string, url: string, loc := #caller_location) {
	edit := mln_style.geo_json_source_type_set_url(id, url)
	apply(t, map_, edit, loc)
}

// Borrows the ids from `events`; the list is in temp memory.
source_changes :: proc(events: []Map_Event) -> []string {
	changes := make([dynamic]string, context.temp_allocator)
	for &event in events {
		if changed, ok := event.(Map_Event_Source_Changed); ok {
			append(&changes, changed.source_id)
		}
	}
	return changes[:]
}

expect_source_changes :: proc(t: ^testing.T, map_: ^Map, expected: []string, loc := #caller_location) {
	events := map_drain_events(map_)
	defer events_destroy(events)
	expect_ids(t, source_changes(events), expected, loc)
}

// For what `map_drain_events` returns.
events_destroy :: proc(events: []Map_Event) {
	support.destroy_all(events[:], map_event_destroy)
	delete(events, context.allocator)
}

// Borrowed: valid until the map's style changes.
the_source :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> ^mln_style.Source {
	source := map_source(map_, "source")
	if source == nil {
		testing.fail_now(t, "the source", loc)
	}
	return source
}

// Borrowed: valid until the map's style changes.
the_data :: proc(t: ^testing.T, $S: typeid, map_: ^Map, loc := #caller_location) -> ^mln_style.Source_Data(S) {
	data := mln_style.source_data_recover(S, the_source(t, map_, loc))
	if data == nil {
		testing.fail_now(t, "the source's data", loc)
	}
	return data
}

// A TileJSON that fails to load fails the style's load, with the reason.
@(test)
map__tests__style_sources__a_tilejson_that_fails_to_load_reports_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Source, {
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
			testing.expect_value((^testing.T)(env), resource.url, "url")
			return response_error(resource_error_make(.Other, "Failed by the test case"))
		},
		env = t,
	})
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	unwrap(t, map_add_source(&map_, mln_style.tileset_vector_source("source", strings.clone("url"), no_tileset())))
	run_until(&map_, &run_loop, proc(map_: ^Map) -> bool {return map_.loader.last_error != nil})
	testing.expect_value(t, map_.loader.last_error.message, "Failed by the test case")
	testing.expect(t, !map_style_loaded(&map_))
}

// A TileJSON's tileset reaches the style, which reports the source changed.
@(test)
map__tests__style_sources__a_tilejson_describes_its_source :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Source, {
		call = proc(_: rawptr, _: ^Resource) -> Maybe(Response) {
			return data_response(transmute([]u8)string(`{"tiles": ["tiles"], "attribution": "a"}`))
		},
	})
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	unwrap(t, map_add_source(&map_, mln_style.tileset_vector_source("source", strings.clone("url"), no_tileset())))
	testing.expect(t, !map_style_loaded(&map_))
	run_until(&map_, &run_loop, map_style_loaded)
	attribution, ok := registry_source_attribution(map_.registry, the_source(t, &map_))
	defer delete(attribution)
	testing.expect(t, ok && attribution == "a")
	expect_source_changes(t, &map_, {"source"})
}

// A tileset that the style lists is the source's description from the
// first version that holds it.
@(test)
map__tests__style_sources__an_inline_tileset_describes_its_source_at_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	defer support.arc_release(file_source)
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	tileset := no_tileset()
	tileset.tiles = slice.clone_to_dynamic([]string{strings.clone("tiles")})
	unwrap(t, map_add_source(&map_, mln_style.tileset_vector_source("source", nil, tileset)))
	data := the_data(t, mln_style.Vector_Source_Type, &map_)
	description := mln_style.source_data_description(data, mln_style.Tileset)
	if description == nil {
		testing.fail_now(t, "a tileset")
	}
	testing.expectf(t, slice.equal(description.tiles[:], []string{"tiles"}), "%v", description.tiles)
	testing.expect(t, map_style_loaded(&map_))
}

// A GeoJSON source given a URL loads again, from it.
@(test)
map__tests__style_sources__a_geojson_url_loads_the_source_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Source, {
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
			testing.expect_value((^testing.T)(env), resource.url, "http://source-url.ext")
			point := `{"geometry": {"type": "Point", "coordinates": [1.1, 1.1]}, "type": "Feature", "properties": {}}`
			return data_response(transmute([]u8)point)
		},
		env = t,
	})
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	unwrap(t, map_add_source(&map_, mln_style.geojson_source("source", mln_style.geo_json_options_default_options())))
	testing.expect(t, map_style_loaded(&map_))
	set_geojson_url(t, &map_, "source", "http://source-url.ext")
	testing.expect(t, !map_style_loaded(&map_))
	run_until(&map_, &run_loop, map_style_loaded)
	source := map_source(&map_, "source")
	testing.expect(t, source != nil && geojson_data(source) != nil)
}

// Data set while a URL's data builds in the background wins over it.
@(test)
map__tests__style_sources__geojson_data_set_during_a_url_build_wins :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Source, {call = respond_one_point})
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	unwrap(t, map_add_source(&map_, mln_style.geojson_source("source", mln_style.geo_json_options_default_options())))
	set_geojson_url(t, &map_, "source", "url")
	// The URL's data arrives and starts building in the background.
	stub_file_source_respond_to_all(file_source)
	map_process_events(&map_)

	options := the_data(t, mln_style.Geo_Json_Source_Type, &map_).options.options
	points, parse_err := geojson.geo_json_from_json_str(geojson_points(2))
	testing.expectf(t, parse_err == nil, "%v", parse_err)
	data, data_err := test_geo_json_create(points, options)
	unwrap(t, data_err)
	edit := set_data("source", data)
	apply(t, &map_, edit)
	testing.expect(t, map_style_loaded(&map_))

	// The build's reply finds the source moved on.
	pool_run_all(&map_.pool)
	run_until(&map_, &run_loop, has_no_reports)
	testing.expect_value(t, feature_count(&map_, "source"), 2)
}

// A URL set while an earlier URL's data builds in the background wins over
// it: the source waits for the new URL's data.
@(test)
map__tests__style_sources__a_geojson_url_set_during_a_url_build_wins :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Source, {
		call = proc(_: rawptr, resource: ^Resource) -> Maybe(Response) {
			return data_response(transmute([]u8)geojson_points(1 if resource.url == "old" else 2))
		},
	})
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	unwrap(t, map_add_source(&map_, mln_style.geojson_source("source", mln_style.geo_json_options_default_options())))
	set_geojson_url(t, &map_, "source", "old")
	// The old URL's data arrives and starts building in the background.
	stub_file_source_respond_to_all(file_source)
	map_process_events(&map_)

	set_geojson_url(t, &map_, "source", "new")
	pool_run_all(&map_.pool)
	run_until(&map_, &run_loop, has_no_reports)
	testing.expect(t, !map_style_loaded(&map_))
	testing.expect_value(t, feature_count(&map_, "source"), 0)

	stub_file_source_respond_to_all(file_source)
	run_until(&map_, &run_loop, map_style_loaded)
	testing.expect_value(t, feature_count(&map_, "source"), 2)
}

// A description that builds while the source changes keeps the change.
@(test)
map__tests__style_sources__a_geojson_build_keeps_the_synchronous_update_override :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_create(.Manual)
	defer support.arc_release(file_source)
	stub_file_source_set_response(file_source, .Source, {call = respond_one_point})
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	options := mln_style.geo_json_options_default()
	options.synchronous_update = true
	shared := support.arc_create(options, mln_style.geo_json_options_destroy)
	unwrap(t, map_add_source(&map_, mln_style.geojson_source("source", shared)))
	set_geojson_url(t, &map_, "source", "url")
	stub_file_source_respond_to_all(file_source)
	map_process_events(&map_)
	events_destroy(map_drain_events(&map_))

	edit := mln_style.geo_json_source_type_set_synchronous("source", false)
	apply(t, &map_, edit)
	expect_source_changes(t, &map_, {"source"})

	run_until(&map_, &run_loop, map_style_loaded)
	testing.expect_value(t, feature_count(&map_, "source"), 1)
	source := the_data(t, mln_style.Geo_Json_Source_Type, &map_)
	testing.expect(t, !source.options.synchronous_update)
}

// An image source loads its URL's image, and an image set later replaces
// it and reports the source changed.
@(test)
map__tests__style_sources__an_image_source_takes_the_image_it_is_given :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The source's image, or nil. Borrowed: valid until the map's style
	// changes. The tests' image source type describes a source by the shared
	// image (`test_image_source_type`).
	image :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> ^mln_style.Premultiplied_Image {
		data := the_data(t, mln_style.Image_Source_Type, map_, loc)
		description := mln_style.source_data_description(data, ^mln_style.Shared_Premultiplied_Image)
		return &description^.premultiplied_image if description != nil else nil
	}

	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	defer support.arc_release(file_source)
	stub_file_source_set_global_response(file_source, {
		call = proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
			testing.expect_value((^testing.T)(env), resource.url, "http://url")
			path := testkit.crate_file("crates/core/engine", "testdata/test/fixtures/image/no_profile.png")
			data, err := os.read_entire_file(path, context.allocator)
			fmt.assertf(err == nil, "%s: %v", path, err)
			defer delete(data)
			return data_response(data)
		},
		env = t,
	})
	map_ := map_over(file_source)
	defer map_destroy(&map_)
	corner := mln_style.Lat_Lng{}
	unwrap(t, map_add_source(&map_, mln_style.image_source("source", {corner, corner, corner, corner})))
	edit := mln_style.image_source_type_set_url("source", "http://url")
	apply(t, &map_, edit)
	run_until(&map_, &run_loop, map_style_loaded)
	testing.expect(t, image(t, &map_) != nil)
	events_destroy(map_drain_events(&map_))

	rgba := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 1})
	pixels := [8]u8{255, 254, 253, 0, 255, 254, 253, 0}
	testing.expect_value(t, len(rgba.data), len(pixels))
	copy(rgba.data[:], pixels[:])
	edit = set_image("source", rgba)
	apply(t, &map_, edit)
	expect_source_changes(t, &map_, {"source"})
	replaced := image(t, &map_)
	if replaced == nil {
		testing.fail_now(t, "an image")
	}
	testing.expect_value(t, replaced.size, {2, 1})
	testing.expect(t, map_style_loaded(&map_))
}

// The GeoJSON that a style gives is indexed as its source loads, in the
// background, and the style loads once it is.
@(test)
map__tests__style_sources__inline_geojson_loads_in_the_background :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	map_ := map_over(file_source)
	support.arc_release(file_source)
	defer map_destroy(&map_)
	points := geojson_points(3)
	map_load_style_json(
		&map_,
		strings.concatenate(
			{`{"version":8,"sources":{"source":{"type":"geojson","data":`, points, `}},"layers":[]}`},
			context.temp_allocator,
		),
	)
	testing.expect(t, map_source(&map_, "source") != nil, "the style parsed")
	run_until(&map_, &run_loop, map_style_loaded)
	testing.expect_value(t, feature_count(&map_, "source"), 3)
}

// GeoJSON that the style gives but that doesn't describe its source fails
// the source as it loads, not the style: the style loads, and the source
// has no data.
@(test)
map__tests__style_sources__invalid_inline_geojson_fails_the_source_not_the_style :: proc(t: ^testing.T) {
	testkit.begin(t)
	run_loop := queue_make(struct {})
	defer queue_destroy(&run_loop)
	file_source := stub_file_source_on_queue(&run_loop, .Asynchronous)
	map_ := map_over(file_source)
	support.arc_release(file_source)
	defer map_destroy(&map_)
	map_load_style_json(
		&map_,
		`{"version":8,"sources":{"source":{"type":"geojson","data":{"type":"Nothing"}}},"layers":[]}`,
	)
	testing.expect(t, map_source(&map_, "source") != nil, "the style parsed")
	run_until(&map_, &run_loop, map_style_loaded)
	source := map_source(&map_, "source")
	testing.expect(t, source == nil || geojson_data(source) == nil)
}
