#+test
#+private file
package mln_builtins

import "core:slice"
import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import geojson "mln:third_party/geojson"

EMPTY_STYLE :: `{"version":8,"sources":{},"layers":[]}`
POINT_A :: `{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[0.0,0.0]},"properties":{"name":"a"}}]}`
POINT_B :: `{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[10.0,10.0]},"properties":{"name":"b"}}]}`

LINE :: `{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"LineString","coordinates":[[0,0],[1,1]]},"properties":{}}]}`

// The data of `json_`: the caller's to free, or to give to the proc that takes
// it over.
geojson_of :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> geojson.Geo_Json {
	parsed, err := parse_geojson(json_)
	testing.expect(t, err == nil, "GeoJSON", loc = loc)
	return parsed
}

expect_kind :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	message: string,
	loc := #caller_location,
) -> bool {
	if !testing.expect(t, err != nil, message, loc = loc) {
		return false
	}
	return testing.expect_value(t, err.kind, kind, loc)
}

// The error's text, in temp memory.
to_string :: proc(err: mln_style.Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	mln_style.error_format(&b, err)
	return strings.to_string(b)
}

// The test's context, which its map shares. Free it with `test_map_destroy`.
Test_Map :: struct {
	ctx:  mln_engine.Context, // Owned.
	map_: mln_engine.Map, // Owned.
}

test_map :: proc(t: ^testing.T, loc := #caller_location) -> (self: Test_Map, ok: bool) {
	options: mln_engine.Context_Options
	err: mln_style.Error
	self.ctx, err = mln_engine.context_with_registry(&options, registry())
	testing.expect(t, err == nil, "context", loc = loc) or_return
	self.map_, err = mln_engine.context_create_map(&self.ctx, mln_engine.MAP_OPTIONS_DEFAULT)
	if !testing.expect(t, err == nil, "map", loc = loc) {
		mln_engine.context_destroy(&self.ctx)
		return self, false
	}
	return self, true
}

test_map_destroy :: proc(self: ^Test_Map) {
	mln_engine.map_destroy(&self.map_)
	mln_engine.context_destroy(&self.ctx)
}

// Checks the `name` of the tile's first feature.
expect_name :: proc(t: ^testing.T, tile: ^Shared_Tile_Features, name: string, loc := #caller_location) {
	if !testing.expect(t, len(tile.geo_json_features) > 0, loc = loc) {
		return
	}
	value, found := mln_style.sorted_map_get(&tile.geo_json_features[0].properties.property_map, "name")
	expected := mln_style.Feature_Value(name)
	testing.expect(t, found && mln_style.feature_value_equal(value, &expected), loc = loc)
}

// Clustering takes a feature collection of points, or of anything a
// filter may drop, and names what it refuses.
clustering_takes_a_collection_of_points :: proc(
	t: ^testing.T,
	json_: string,
	filtered: bool,
	refused: Maybe(string),
	loc := #caller_location,
) {
	parsed := geojson_of(t, json_, loc)
	defer geojson.geo_json_destroy(&parsed)
	error := check_clusterable(&parsed, filtered)
	reason, refuses := refused.?
	if !refuses {
		testing.expectf(t, error == nil, "%s", to_string(error), loc = loc)
		return
	}
	if !expect_kind(t, error, .Invalid_Argument, "refused", loc) {
		return
	}
	testing.expectf(t, strings.contains(error.message, reason), "%s", error.message, loc = loc)
}

@(test)
map_ext__tests__clustering_takes_a_collection_of_points__case_1_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	clustering_takes_a_collection_of_points(t, POINT_A, false, nil)
}

@(test)
map_ext__tests__clustering_takes_a_collection_of_points__case_2_an_empty_collection :: proc(t: ^testing.T) {
	testkit.begin(t)
	clustering_takes_a_collection_of_points(t, `{"type":"FeatureCollection","features":[]}`, false, nil)
}

@(test)
map_ext__tests__clustering_takes_a_collection_of_points__case_3_a_line_that_a_filter_may_drop :: proc(t: ^testing.T) {
	testkit.begin(t)
	clustering_takes_a_collection_of_points(t, LINE, true, nil)
}

@(test)
map_ext__tests__clustering_takes_a_collection_of_points__case_4_a_line :: proc(t: ^testing.T) {
	testkit.begin(t)
	clustering_takes_a_collection_of_points(t, LINE, false, "feature 0 has LineString geometry")
}

@(test)
map_ext__tests__clustering_takes_a_collection_of_points__case_5_a_bare_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	clustering_takes_a_collection_of_points(
		t,
		`{"type":"Point","coordinates":[0,0]}`,
		false,
		"the data is a bare geometry",
	)
}

@(test)
map_ext__tests__clustering_takes_a_collection_of_points__case_6_a_single_feature :: proc(t: ^testing.T) {
	testkit.begin(t)
	clustering_takes_a_collection_of_points(
		t,
		`{"type":"Feature","geometry":{"type":"Point","coordinates":[0,0]},"properties":{}}`,
		false,
		"the data is a single feature",
	)
}

@(test)
map_ext__tests__parse_geojson_parses_valid_and_rejects_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	parsed, err := parse_geojson(POINT_A)
	defer geojson.geo_json_destroy(&parsed)
	testing.expect(t, err == nil, "valid GeoJSON")
	_, is_collection := parsed.(geojson.Feature_Collection)
	testing.expect(t, is_collection)

	_, bad_json := parse_geojson("{not json")
	if expect_kind(t, bad_json, .Invalid_Argument, "invalid JSON fails") {
		testing.expect(t, strings.contains(to_string(bad_json), "not valid JSON"))
	}

	_, bad_geojson := parse_geojson(`{"type":"Unknown"}`)
	if expect_kind(t, bad_geojson, .Invalid_Argument, "invalid GeoJSON fails") {
		testing.expect(t, strings.contains(to_string(bad_geojson), "invalid"))
	}
}

@(test)
map_ext__tests__geojson_source_options_preserve_the_height_reference :: proc(t: ^testing.T) {
	testkit.begin(t)
	registry_ := registry()
	defer support.arc_release(registry_)
	for height_mode in ([]Maybe(mln_style.Height_Mode){nil, .Absolute, .Ground}) {
		options := geo_json_source_options_default()
		defer geo_json_source_options_destroy(&options)
		options.height_mode = height_mode
		core, err := geo_json_source_options_to_core(&options, mln_engine.registry_functions(registry_))
		defer mln_style.geo_json_options_destroy(&core)
		testing.expect(t, err == nil)
		testing.expect_value(t, core.height_mode, height_mode)
		back := geo_json_source_options_from_core(&core)
		defer geo_json_source_options_destroy(&back)
		testing.expect(t, geo_json_source_options_equal(&back, &options))
	}
}

@(test)
map_ext__tests__add_and_update_geojson_source_on_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, made := test_map(t)
	if !made do return
	defer test_map_destroy(&test)
	map_ := &test.map_
	options := geo_json_source_options_default()
	defer geo_json_source_options_destroy(&options)

	before_style := map_add_geojson_source(map_, "points", geojson_of(t, POINT_A), &options)
	expect_kind(t, before_style, .Invalid_State, "style must be loaded")

	testing.expect(t, mln_engine.map_set_style_json(map_, EMPTY_STYLE) == nil, "empty style")
	added := map_add_geojson_source(map_, "points", geojson_of(t, POINT_A), &options)
	testing.expect(t, added == nil, "add GeoJSON source")

	{
		source := mln_engine.map_source(map_, "points")
		if !testing.expect(t, source != nil, "source exists") do return
		first := geojson_data(source)
		if !testing.expect(t, first != nil, "GeoJSON data attached") do return
		tile := geo_json_data_tile(first, mln_style.canonical_tile_id_make(0, 0, 0))
		defer support.arc_release(tile)
		testing.expect_value(t, len(tile.geo_json_features), 1)
		expect_name(t, tile, "a")
	}

	duplicate := map_add_geojson_source(map_, "points", geojson_of(t, POINT_A), &options)
	expect_kind(t, duplicate, .Already_Exists, "duplicate source fails")

	replaced := map_set_geojson_source_data(map_, "points", geojson_of(t, POINT_B))
	testing.expect(t, replaced == nil, "update GeoJSON source")
	{
		source := mln_engine.map_source(map_, "points")
		if !testing.expect(t, source != nil, "source exists") do return
		updated := geojson_data(source)
		if !testing.expect(t, updated != nil, "updated GeoJSON data") do return
		tile := geo_json_data_tile(updated, mln_style.canonical_tile_id_make(0, 0, 0))
		defer support.arc_release(tile)
		testing.expect_value(t, len(tile.geo_json_features), 1)
		expect_name(t, tile, "b")
	}

	missing := map_set_geojson_source_data(map_, "missing", geojson_of(t, POINT_B))
	expect_kind(t, missing, .Not_Found, "missing source fails")

	bad_options := geo_json_source_options_default()
	defer geo_json_source_options_destroy(&bad_options)
	bad_options.max_zoom = 25
	invalid := map_add_geojson_source(map_, "bad", geojson_of(t, POINT_A), &bad_options)
	expect_kind(t, invalid, .Invalid_Argument, "out-of-range options fail")
}

// The data of the image source `overlay`; without one the test fails.
overlay :: proc(
	t: ^testing.T,
	map_: ^mln_engine.Map,
	loc := #caller_location,
) -> ^mln_style.Source_Data(mln_style.Image_Source_Type) {
	source := mln_engine.map_source(map_, "overlay")
	if !testing.expect(t, source != nil, "source exists", loc = loc) {
		return nil
	}
	data := mln_style.source_data_recover(mln_style.Image_Source_Type, source)
	testing.expect(t, data != nil, "image source", loc = loc)
	return data
}

// Checks the pixels of the image that `data` describes, which is the shared
// image itself.
expect_pixels :: proc(
	t: ^testing.T,
	data: ^mln_style.Source_Data(mln_style.Image_Source_Type),
	pixels: []u8,
	loc := #caller_location,
) {
	image := mln_style.source_data_description(data, ^mln_style.Shared_Premultiplied_Image)
	testing.expect(t, image != nil && slice.equal(image^.premultiplied_image.data[:], pixels), loc = loc)
}

@(test)
map_ext__tests__add_and_update_image_source_on_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, made := test_map(t)
	if !made do return
	defer test_map_destroy(&test)
	map_ := &test.map_
	testing.expect(t, mln_engine.map_set_style_json(map_, EMPTY_STYLE) == nil, "empty style")

	coords: [4]mln_style.Lat_Lng
	for at, i in ([4][2]f64{{1.0, 0.0}, {1.0, 1.0}, {0.0, 1.0}, {0.0, 0.0}}) {
		err: mln_style.Error
		coords[i], err = mln_style.lat_lng_make(at[0], at[1])
		testing.expect(t, err == nil, "latlng")
	}
	red := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{255, 0, 0, 255}),
	}
	blue := mln_style.Bitmap_Image(mln_style.Premultiplied) {
		size = {1, 1},
		data = slice.clone_to_dynamic([]u8{0, 0, 255, 255}),
	}

	testing.expect(t, map_add_image_source(map_, "overlay", red, coords) == nil, "add image source")
	if data := overlay(t, map_); data != nil {
		testing.expect_value(t, data.options.coordinates, coords)
		expect_pixels(t, data, {255, 0, 0, 255})
	}

	testing.expect(t, map_set_image_source(map_, "overlay", blue) == nil, "update image source")
	if data := overlay(t, map_); data != nil {
		expect_pixels(t, data, {0, 0, 255, 255})
	}
}

@(test)
map_ext__tests__coalesced_geojson_latest_wins_and_sync_supersedes_inflight :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, made := test_map(t)
	if !made do return
	defer test_map_destroy(&test)
	map_ := &test.map_
	testing.expect(t, mln_engine.map_set_style_json(map_, EMPTY_STYLE) == nil, "empty style")
	options := geo_json_source_options_default()
	defer geo_json_source_options_destroy(&options)
	added := map_add_geojson_source(map_, "pts", geojson_of(t, POINT_A), &options)
	testing.expect(t, added == nil, "add GeoJSON source")

	coalesced := coalesced_geo_json_default(u32, nil)
	defer coalesced_geo_json_destroy(&coalesced)
	submission1, _, err1 := coalesced_geo_json_submit(&coalesced, map_, "pts", POINT_A, 1)
	defer geo_json_submission_destroy(&submission1, nil)
	testing.expect(t, err1 == nil, "submit 1")
	start, starts := &submission1.(Geo_Json_Submission_Start(u32))
	if !testing.expect(t, starts, "first submit must start a build") do return
	testing.expect_value(t, len(start.cancelled), 0)

	submission2, _, err2 := coalesced_geo_json_submit(&coalesced, map_, "pts", POINT_B, 2)
	defer geo_json_submission_destroy(&submission2, nil)
	testing.expect(t, err2 == nil, "submit 2")
	queued2, queues2 := submission2.(Geo_Json_Submission_Queued(u32))
	if !testing.expect(t, queues2, "second submit must queue behind in-flight build") do return
	testing.expect_value(t, queued2.superseded, nil)

	submission3, _, err3 := coalesced_geo_json_submit(&coalesced, map_, "pts", POINT_A, 3)
	defer geo_json_submission_destroy(&submission3, nil)
	testing.expect(t, err3 == nil, "submit 3")
	queued3, queues3 := submission3.(Geo_Json_Submission_Queued(u32))
	if !testing.expect(t, queues3, "third submit must supersede waiting build") do return
	testing.expect_value(t, queued3.superseded, 2)

	// Flip synchronous tiling on and submit 4: it must install immediately
	// and cancel both the in-flight build (1) and the waiting build (3).
	enabled := map_set_style_source_options(map_, "pts", {synchronous_tiling = true})
	testing.expect(t, enabled == nil, "enable synchronous tiling")
	submission4, _, err4 := coalesced_geo_json_submit(&coalesced, map_, "pts", POINT_B, 4)
	defer geo_json_submission_destroy(&submission4, nil)
	testing.expect(t, err4 == nil, "sync submit 4")
	installed, installs := submission4.(Geo_Json_Submission_Installed(u32))
	if !testing.expect(t, installs, "synchronous submit must install immediately") do return
	testing.expect_value(t, installed.callback, 4)
	testing.expect(t, slice.equal(installed.cancelled[:], []u32{1, 3}))

	// Finishing the stale build 1 must neither overwrite 4 nor start 3.
	job1 := start.job
	start.job = nil
	built1 := geo_json_build_job_build(job1)
	finished := coalesced_geo_json_finish(&coalesced, map_, built1)
	defer geo_json_finished_destroy(&finished, nil)
	testing.expect(t, finished.finished == nil)
	testing.expect(t, finished.next == nil)
	testing.expect(t, finished.cancelled_waiting == nil)

	source := mln_engine.map_source(map_, "pts")
	if !testing.expect(t, source != nil, "source exists") do return
	data := geojson_data(source)
	if !testing.expect(t, data != nil, "GeoJSON data") do return
	tile := geo_json_data_tile(data, mln_style.canonical_tile_id_make(0, 0, 0))
	defer support.arc_release(tile)
	expect_name(t, tile, "b")
}

// A coordinator destroys the callbacks (the runtime's replies) that it still
// tracks, and an outcome that nobody handles its own.
@(test)
port__map_ext__dropping_a_coordinator_and_its_outcomes_drops_each_callback_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, made := test_map(t)
	if !made do return
	defer test_map_destroy(&test)
	map_ := &test.map_
	testing.expect(t, mln_engine.map_set_style_json(map_, EMPTY_STYLE) == nil, "empty style")
	options := geo_json_source_options_default()
	defer geo_json_source_options_destroy(&options)
	added := map_add_geojson_source(map_, "pts", geojson_of(t, POINT_A), &options)
	testing.expect(t, added == nil, "add GeoJSON source")

	// Counts its drops in the test's tally.
	Callback :: struct {
		drops: ^int, // Borrowed: valid until the test ends.
	}
	destroy_callback :: proc(callback: ^Callback) {
		callback.drops^ += 1
	}
	drops: [5]int
	coalesced := coalesced_geo_json_default(Callback, destroy_callback)
	defer coalesced_geo_json_destroy(&coalesced)
	submit :: proc(
		t: ^testing.T,
		coalesced: ^Coalesced_Geo_Json(Callback),
		map_: ^mln_engine.Map,
		json_: string,
		drops: ^int,
	) -> Geo_Json_Submission(Callback) {
		submission, _, err := coalesced_geo_json_submit(coalesced, map_, "pts", json_, Callback{drops})
		testing.expect(t, err == nil, "submit")
		return submission
	}

	// 0 builds; its job is dropped unbuilt, which leaves its callback tracked.
	started := submit(t, &coalesced, map_, POINT_A, &drops[0])
	geo_json_submission_destroy(&started, destroy_callback)
	testing.expect_value(t, drops, [5]int{})
	// 2 supersedes 1, which goes with the submission.
	queued := submit(t, &coalesced, map_, POINT_B, &drops[1])
	geo_json_submission_destroy(&queued, destroy_callback)
	testing.expect_value(t, drops, [5]int{})
	queued = submit(t, &coalesced, map_, POINT_A, &drops[2])
	geo_json_submission_destroy(&queued, destroy_callback)
	testing.expect_value(t, drops, [5]int{0, 1, 0, 0, 0})

	// A refused submission gives its callback back, undropped.
	_, refused, err := coalesced_geo_json_submit(&coalesced, map_, "pts", "{not json", Callback{&drops[3]})
	testing.expect(t, err != nil, "invalid JSON fails")
	testing.expect(t, refused.drops == &drops[3])
	testing.expect_value(t, drops, [5]int{0, 1, 0, 0, 0})
	destroy_callback(&refused)

	// The coordinator drops the building and the waiting callback.
	coalesced_geo_json_destroy(&coalesced)
	testing.expect_value(t, drops, [5]int{1, 1, 1, 1, 0})

	// An unhandled outcome of a build drops its callback.
	coalesced = coalesced_geo_json_default(Callback, destroy_callback)
	restarted := submit(t, &coalesced, map_, POINT_A, &drops[4])
	defer geo_json_submission_destroy(&restarted, destroy_callback)
	start, starts := &restarted.(Geo_Json_Submission_Start(Callback))
	if !testing.expect(t, starts, "a new coordinator starts a build") do return
	job := start.job
	start.job = nil
	finished := coalesced_geo_json_finish(&coalesced, map_, geo_json_build_job_build(job))
	outcome, ok := finished.finished.?
	testing.expect(t, ok && outcome.err == nil, "installs the data")
	geo_json_finished_destroy(&finished, destroy_callback)
	testing.expect_value(t, drops, [5]int{1, 1, 1, 1, 1})
}

// A finished build starts the waiting one, and a source that left the style
// cancels what waits for it.
@(test)
port__map_ext__a_finished_build_starts_the_waiting_one_unless_its_source_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, made := test_map(t)
	if !made do return
	defer test_map_destroy(&test)
	map_ := &test.map_
	testing.expect(t, mln_engine.map_set_style_json(map_, EMPTY_STYLE) == nil, "empty style")
	options := geo_json_source_options_default()
	defer geo_json_source_options_destroy(&options)
	testing.expect(t, map_add_geojson_source(map_, "pts", geojson_of(t, POINT_A), &options) == nil)
	coalesced := coalesced_geo_json_default(u32, nil)
	defer coalesced_geo_json_destroy(&coalesced)

	submit :: proc(
		t: ^testing.T,
		coalesced: ^Coalesced_Geo_Json(u32),
		map_: ^mln_engine.Map,
		json_: string,
		callback: u32,
		loc := #caller_location,
	) -> (
		job: ^Geo_Json_Build_Job,
	) {
		submission, _, err := coalesced_geo_json_submit(coalesced, map_, "pts", json_, callback)
		defer geo_json_submission_destroy(&submission, nil)
		testing.expect(t, err == nil, "submit", loc = loc)
		if start, starts := &submission.(Geo_Json_Submission_Start(u32)); starts {
			job = start.job
			start.job = nil
		}
		return job
	}

	first := submit(t, &coalesced, map_, POINT_A, 1)
	if !testing.expect(t, first != nil) do return
	testing.expect(t, submit(t, &coalesced, map_, POINT_B, 2) == nil)
	finished := coalesced_geo_json_finish(&coalesced, map_, geo_json_build_job_build(first))
	outcome, ok := finished.finished.?
	testing.expect(t, ok && outcome.callback == 1 && outcome.err == nil)
	testing.expect(t, finished.cancelled_waiting == nil)
	if !testing.expect(t, finished.next != nil) do return
	finished = coalesced_geo_json_finish(&coalesced, map_, geo_json_build_job_build(finished.next))
	outcome, ok = finished.finished.?
	testing.expect(t, ok && outcome.callback == 2 && outcome.err == nil)
	testing.expect(t, finished.next == nil && finished.cancelled_waiting == nil)
	testing.expect_value(t, len(coalesced.entries), 0)
	if data := geojson_data(mln_engine.map_source(map_, "pts")); testing.expect(t, data != nil) {
		tile := geo_json_data_tile(data, mln_style.canonical_tile_id_make(0, 0, 0))
		defer support.arc_release(tile)
		expect_name(t, tile, "b")
	}

	// Data set meanwhile refuses the build; the waiting data goes on.
	first = submit(t, &coalesced, map_, POINT_A, 3)
	testing.expect(t, submit(t, &coalesced, map_, POINT_A, 4) == nil)
	testing.expect(t, submit(t, &coalesced, map_, POINT_A, 5) == nil)
	testing.expect_value(t, testkit.maybe(coalesced_geo_json_cancel_waiting(&coalesced, "pts")), 5)
	testing.expect_value(t, testkit.maybe(coalesced_geo_json_cancel_waiting(&coalesced, "pts")), nil)
	testing.expect(t, map_set_geojson_source_data(map_, "pts", geojson_of(t, POINT_B)) == nil)
	finished = coalesced_geo_json_finish(&coalesced, map_, geo_json_build_job_build(first))
	outcome, ok = finished.finished.?
	testing.expect(t, ok && outcome.callback == 3)
	expect_kind(t, outcome.err, .Cancelled, "replaced data cancels the build")
	testing.expect(t, finished.next == nil && finished.cancelled_waiting == nil)

	// Without its source, the build and what waits for it are cancelled.
	first = submit(t, &coalesced, map_, POINT_A, 6)
	testing.expect(t, submit(t, &coalesced, map_, POINT_B, 7) == nil)
	source, removed := mln_engine.map_remove_source(map_, "pts")
	testing.expect(t, removed)
	mln_style.source_destroy(&source)
	finished = coalesced_geo_json_finish(&coalesced, map_, geo_json_build_job_build(first))
	outcome, ok = finished.finished.?
	testing.expect(t, ok && outcome.callback == 6)
	expect_kind(t, outcome.err, .Cancelled, "a build of no source")
	testing.expect(t, finished.next == nil)
	testing.expect_value(t, finished.cancelled_waiting, 7)

	// Another source under the ID starts afresh, and `reconcile` cancels
	// what a source that left still tracks.
	testing.expect(t, map_add_geojson_source(map_, "pts", geojson_of(t, POINT_A), &options) == nil)
	geo_json_build_job_destroy(submit(t, &coalesced, map_, POINT_A, 8))
	testing.expect(t, submit(t, &coalesced, map_, POINT_B, 9) == nil)
	kept := coalesced_geo_json_reconcile(&coalesced, map_)
	defer delete(kept, coalesced.allocator)
	testing.expect_value(t, len(kept), 0)
	source, removed = mln_engine.map_remove_source(map_, "pts")
	testing.expect(t, removed)
	mln_style.source_destroy(&source)
	testing.expect(t, map_add_geojson_source(map_, "pts", geojson_of(t, POINT_A), &options) == nil)
	submission, _, err := coalesced_geo_json_submit(&coalesced, map_, "pts", POINT_A, 10)
	defer geo_json_submission_destroy(&submission, nil)
	testing.expect(t, err == nil)
	restarted, restarts := submission.(Geo_Json_Submission_Start(u32))
	testing.expect(t, restarts && slice.equal(restarted.cancelled[:], []u32{8, 9}))
	source, removed = mln_engine.map_remove_source(map_, "pts")
	testing.expect(t, removed)
	mln_style.source_destroy(&source)
	cancelled := coalesced_geo_json_reconcile(&coalesced, map_)
	defer delete(cancelled, coalesced.allocator)
	testing.expect(t, slice.equal(cancelled, []u32{10}))
	drained := coalesced_geo_json_drain_all(&coalesced)
	defer delete(drained, coalesced.allocator)
	testing.expect_value(t, len(drained), 0)
}

// The cluster queries, and the options' cluster properties, there and back.
@(test)
port__map_ext__cluster_queries_read_a_clustered_source_with_its_properties :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, made := test_map(t)
	if !made do return
	defer test_map_destroy(&test)
	map_ := &test.map_
	testing.expect(t, mln_engine.map_set_style_json(map_, EMPTY_STYLE) == nil, "empty style")
	options := geo_json_source_options_default()
	defer geo_json_source_options_destroy(&options)
	options.cluster = true
	options.cluster_properties = strings.clone(`{"sum":["+",["get","x"]]}`)
	options.attribution = strings.clone("me")

	functions := mln_engine.registry_functions(map_.registry)
	core, core_err := geo_json_source_options_to_core(&options, functions)
	defer mln_style.geo_json_options_destroy(&core)
	testing.expect(t, core_err == nil)
	testing.expect_value(t, mln_style.sorted_map_len(&core.cluster_properties), 1)
	back := geo_json_source_options_from_core(&core)
	defer geo_json_source_options_destroy(&back)
	again, again_err := geo_json_source_options_to_core(&back, functions)
	defer mln_style.geo_json_options_destroy(&again)
	testing.expect(t, again_err == nil)
	back_again := geo_json_source_options_from_core(&again)
	defer geo_json_source_options_destroy(&back_again)
	testing.expect(t, geo_json_source_options_equal(&back, &back_again))
	copied := geo_json_source_options_clone(&back)
	defer geo_json_source_options_destroy(&copied)
	testing.expect(t, geo_json_source_options_equal(&back, &copied))
	testing.expect(t, !geo_json_source_options_equal(&back, &options))

	for json_ in ([]string{"{", "[]", `{"sum":1}`}) {
		bad := geo_json_source_options_default()
		defer geo_json_source_options_destroy(&bad)
		bad.cluster_properties = strings.clone(json_)
		_, bad_err := geo_json_source_options_to_core(&bad, functions)
		expect_kind(t, bad_err, .Invalid_Argument, json_)
	}

	TWO :: `{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[0,0]},"properties":{"x":1}},{"type":"Feature","geometry":{"type":"Point","coordinates":[0,0]},"properties":{"x":2}}]}`
	added := map_add_geojson_source(map_, "pts", geojson_of(t, TWO), &options)
	if !testing.expect(t, added == nil, "add GeoJSON source") do return
	refused := map_set_geojson_source_data(map_, "pts", geojson_of(t, LINE))
	expect_kind(t, refused, .Invalid_Argument, "a clustered source takes points")

	tile := geo_json_data_tile(
		geojson_data(mln_engine.map_source(map_, "pts")),
		mln_style.canonical_tile_id_make(0, 0, 0),
	)
	defer support.arc_release(tile)
	if !testing.expect_value(t, len(tile.geo_json_features), 1) do return
	properties := &tile.geo_json_features[0].properties.property_map
	sum, _ := mln_style.sorted_map_get(properties, "sum")
	three := mln_style.Feature_Value(f64(3))
	testing.expect(t, sum != nil && mln_style.feature_value_equal(sum, &three))
	found, _ := mln_style.sorted_map_get(properties, "cluster_id")
	if !testing.expect(t, found != nil) do return
	id, is_id := found.(u64)
	if !testing.expect(t, is_id) do return
	cluster_id := u32(id)

	sources := map_.style.style.sources
	children, children_err := cluster_children(sources, "pts", cluster_id)
	defer features_destroy(&children)
	testing.expect(t, children_err == nil)
	// Points at one place part only past the last zoom level that clusters.
	testing.expect_value(t, len(children), 2)
	leaves, leaves_err := cluster_leaves(sources, "pts", cluster_id, Page{limit = 10, offset = 1})
	defer features_destroy(&leaves)
	testing.expect(t, leaves_err == nil)
	testing.expect_value(t, len(leaves), 1)
	zoom, zoom_err := cluster_expansion_zoom(sources, "pts", cluster_id)
	testing.expect(t, zoom_err == nil)
	testing.expect_value(t, zoom, options.cluster_max_zoom + 1)

	_, unknown := cluster_children(sources, "pts", 0)
	expect_kind(t, unknown, .Not_Found, "no such cluster")
	_, missing := cluster_children(nil, "pts", cluster_id)
	expect_kind(t, missing, .Not_Found, "no sources")
	_, no_target := map_cluster_children(map_, "pts", cluster_id)
	expect_kind(t, no_target, .Invalid_State, "the map has no target")
	options.cluster = false
	testing.expect(t, map_add_geojson_source(map_, "plain", geojson_of(t, LINE), &options) == nil)
	sources = map_.style.style.sources
	_, unclustered := cluster_children(sources, "plain", cluster_id)
	expect_kind(t, unclustered, .Invalid_Argument, "a source that does not cluster")
}

// `map_update_image_source` and `map_set_geojson_source_url`.
@(test)
port__map_ext__updating_a_source_changes_what_it_shows_and_where :: proc(t: ^testing.T) {
	testkit.begin(t)
	test, made := test_map(t)
	if !made do return
	defer test_map_destroy(&test)
	map_ := &test.map_
	testing.expect(t, mln_engine.map_set_style_json(map_, EMPTY_STYLE) == nil, "empty style")
	pixel :: proc(value: u8) -> mln_style.Premultiplied_Image {
		return mln_style.Bitmap_Image(mln_style.Premultiplied) {
			size = {1, 1},
			data = slice.clone_to_dynamic([]u8{value, 0, 0, 255}),
		}
	}
	coords: [4]mln_style.Lat_Lng
	testing.expect(t, map_add_image_source(map_, "overlay", pixel(1), coords) == nil, "add image source")
	duplicate := map_add_image_source(map_, "overlay", pixel(1), coords)
	expect_kind(t, duplicate, .Already_Exists, "duplicate source fails")

	corner, corner_err := mln_style.lat_lng_make(1, 2)
	testing.expect(t, corner_err == nil)
	coords[0] = corner
	content := Image_Source_Content(pixel(2))
	copied := image_source_content_clone(&content)
	testing.expect(t, map_update_image_source(map_, "overlay", coords, content) == nil)
	if data := overlay(t, map_); data != nil {
		testing.expect_value(t, data.options.coordinates, coords)
		expect_pixels(t, data, {2, 0, 0, 255})
	}
	expect_kind(t, map_update_image_source(map_, "missing", nil, copied), .Not_Found, "missing source")
	url := Image_Source_Content(strings.clone("fixture://b.png"))
	testing.expect(t, map_update_image_source(map_, "overlay", nil, url) == nil)
	if data := overlay(t, map_); data != nil {
		testing.expect_value(t, data.options.url, "fixture://b.png")
	}

	options := geo_json_source_options_default()
	defer geo_json_source_options_destroy(&options)
	testing.expect(t, map_add_geojson_source(map_, "pts", geojson_of(t, POINT_A), &options) == nil)
	expect_kind(t, map_set_image_source(map_, "pts", pixel(3)), .Invalid_Argument, "not an image source")
	expect_kind(t, map_update_image_source(map_, "pts", nil, nil), .Invalid_Argument, "not an image source")
	not_geojson := map_set_style_source_options(map_, "overlay", {synchronous_tiling = true})
	expect_kind(t, not_geojson, .Invalid_Argument, "not a GeoJSON source")
	testing.expect(t, map_set_style_source_options(map_, "overlay", {volatile = true}) == nil)
	testing.expect(t, mln_engine.map_source(map_, "overlay").common.volatile)
	testing.expect(t, map_set_geojson_source_url(map_, "pts", "fixture://a.geojson") == nil)
	source := mln_style.source_data_recover(mln_style.Geo_Json_Source_Type, mln_engine.map_source(map_, "pts"))
	testing.expect(t, source.options.input == mln_style.Geo_Json_Input("fixture://a.geojson"))
}
