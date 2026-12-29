#+test
#+private file
package mln_ffi_runtime_tests_integration

// The map handle's style commands: what the runtime reports of the style's
// sources, layers and images, the checks it makes of GeoJSON sources and their
// data, and the render updates its commands name.

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

EMPTY_GEOJSON_SOURCE :: `{"type":"geojson","data":{"type":"FeatureCollection","features":[]}}`

// In temp memory.
point_collection :: proc(name: string) -> string {
	return strings.concatenate(
		{
			`{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"Point","coordinates":[0,0]},"properties":{"name":"`,
			name,
			`"}}]}`,
		},
		context.temp_allocator,
	)
}

// A runtime whose provider fails every request, so that URL sources never
// reach the network, and one of its maps with an empty style. Destroy the map,
// then the runtime.
styled_map :: proc(loc := #caller_location) -> (runtime_: Test_Runtime, styled: mln_runtime.Map) {
	runtime_ = support_runtime_(loc)
	provider := mln_engine.resource_provider_from_closure({
			call = proc(env: rawptr, request: mln_engine.Resource_Request) {
				err := mln_engine.resource_error_make(.Not_Found, "the style tests serve nothing")
				_ = mln_engine.resource_request_respond(
					request,
					mln_engine.response_error(err, support.process_allocator()),
				)
			},
		})
	wait(command(&runtime_.runtime, mln_runtime.runtime_set_resource_provider, provider), loc)
	styled = map_(&runtime_, loc)
	wait(command(&styled, mln_runtime.map_set_style_json, EMPTY_STYLE), loc)
	return
}

// In temp memory.
json_of :: proc(text: string, loc := #caller_location) -> serde_json.Value {
	value, err := serde_json.from_str(text, context.temp_allocator)
	fmt.assertf(err == nil, "%v: %s", err, text, loc = loc)
	return value
}

// A source of the style as the style JSON that the runtime reports, in temp
// memory; `ok` is false without it.
source_json :: proc(
	map_: ^mln_runtime.Map,
	id: string,
	loc := #caller_location,
) -> (
	value: serde_json.Value,
	ok: bool,
) {
	text: string
	text, ok = wait(command(map_, mln_runtime.map_style_source_json, id), loc).?
	defer delete(text)
	if ok {
		value = json_of(text, loc)
	}
	return
}

// Expects the member `key` of the JSON of the source `id`.
expect_source_member :: proc(
	t: ^testing.T,
	map_: ^mln_runtime.Map,
	id, key: string,
	expected: serde_json.Value,
	loc := #caller_location,
) {
	source, ok := source_json(map_, id, loc)
	testing.expect(t, ok, loc = loc)
	member := serde_json.value_index(source, key)
	testing.expectf(t, serde_json.value_equal(member, expected), "%v, expected %v", member, expected, loc = loc)
}

expect_err :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	message: string,
	loc := #caller_location,
) {
	if expect_kind(t, err, kind, loc = loc) {
		testing.expect_value(t, err.message, message, loc = loc)
	}
}

// The runtime reports each source as its style JSON with the attribution
// its type reports, alone and in the list of every source in style order.
@(test)
actor__style__the_style_reports_each_source_as_its_json :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	add_source := mln_runtime.map_add_style_source_json
	wait(command(&map_, add_source, "remote", `{"type":"raster","url":"fixture://tiles.json"}`))
	inline := `{"type":"raster-dem","attribution":"Fixture tiles","tiles":["fixture://a/{z}/{x}/{y}.png"]}`
	wait(command(&map_, add_source, "inline", inline))
	wait(command(&map_, add_source, "geojson", `{"type":"geojson","data":"fixture://first.geojson"}`))
	wait(command(&map_, mln_runtime.map_set_geojson_source_url, "geojson", "fixture://second.geojson"))

	expect_source_member(t, &map_, "remote", "url", "fixture://tiles.json")
	expect_source_member(t, &map_, "inline", "attribution", "Fixture tiles")
	expect_source_member(t, &map_, "geojson", "data", "fixture://second.geojson")
	_, missing := source_json(&map_, "missing")
	testing.expect(t, !missing)

	text := wait(command(&map_, mln_runtime.map_style_sources_json))
	defer delete(text)
	listed, is_object := json_of(text).(serde_json.Object)
	testing.expect(t, is_object)
	ids := [?]string{"remote", "inline", "geojson"}
	testing.expect_value(t, len(listed), len(ids))
	for member, i in listed {
		testing.expect_value(t, member.key, ids[i])
		source, ok := source_json(&map_, member.key)
		testing.expectf(t, ok && serde_json.value_equal(member.value, source), "%s", member.key)
	}
}

@(test)
actor__style__source_options_change_together_or_not_at_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	add_source := mln_runtime.map_add_style_source_json
	set_options := mln_runtime.map_set_style_source_options
	wait(command(&map_, add_source, "points", EMPTY_GEOJSON_SOURCE))
	wait(command(&map_, add_source, "raster", `{"type":"raster","tiles":["fixture://{z}/{x}/{y}.png"]}`))
	both := mln_builtins.Source_Options {
		volatile           = true,
		synchronous_tiling = true,
	}

	wait(command(&map_, set_options, "points", both))
	expect_source_member(t, &map_, "points", "volatile", true)
	expect_source_member(t, &map_, "points", "synchronousUpdate", true)

	refused := wait_err(command(&map_, set_options, "raster", both))
	expect_err(t, refused, .Invalid_Argument, `source "raster" is not a GeoJSON source`)
	{
		raster, ok := source_json(&map_, "raster")
		testing.expect(t, ok)
		_, has_volatile := serde_json.value_get(raster, "volatile")
		testing.expect(t, !has_volatile)
	}
	wait(command(&map_, set_options, "raster", mln_builtins.Source_Options{volatile = true}))
	expect_source_member(t, &map_, "raster", "volatile", true)
	expect_kind(t, wait_err(command(&map_, set_options, "missing", both)), .Not_Found)
}

// GeoJSON data goes to an existing GeoJSON source, and a clustered one
// checks that it can cluster it (`mln_builtins.check_clusterable`).
@(test)
actor__style__geojson_data_checks_its_source_and_its_options :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	add_source := mln_runtime.map_add_style_source_json
	set_data := mln_runtime.map_set_geojson_source_data
	wait(command(&map_, add_source, "plain", EMPTY_GEOJSON_SOURCE))
	clustered := `{"type":"geojson","data":{"type":"FeatureCollection","features":[]},"cluster":true}`
	wait(command(&map_, add_source, "clustered", clustered))
	line := `{"type":"FeatureCollection","features":[{"type":"Feature","geometry":{"type":"LineString","coordinates":[[0,0],[1,1]]},"properties":{}}]}`

	wait(command(&map_, set_data, "plain", line))
	expect_kind(t, wait_err(command(&map_, set_data, "clustered", line)), .Invalid_Argument)
	expect_kind(t, wait_err(command(&map_, set_data, "plain", "garbage")), .Invalid_Argument)
	missing := wait_err(command(&map_, set_data, "missing", point_collection("lost")))
	expect_err(t, missing, .Not_Found, `source "missing" does not exist`)
	wait(command(&map_, add_source, "raster", `{"type":"raster","tiles":["fixture://{z}/{x}/{y}.png"]}`))
	raster := wait_err(command(&map_, set_data, "raster", point_collection("lost")))
	testing.expect(t, raster != nil && raster.message == `source "raster" is not a GeoJSON source`)
}

// Expects a command that succeeded or was cancelled.
done_or_cancelled :: proc(t: ^testing.T, err: mln_style.Error, loc := #caller_location) {
	if err != nil {
		testing.expectf(t, err.kind == .Cancelled, "%v: %s", err.kind, err.message, loc = loc)
	}
}

@(test)
actor__style__only_the_newest_waiting_geojson_data_follows_the_data_being_built :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	set_data := mln_runtime.map_set_geojson_source_data
	wait(command(&map_, mln_runtime.map_add_style_source_json, "points", EMPTY_GEOJSON_SOURCE))
	first := start(command(&map_, set_data, "points", point_collection("first")))
	middle := start(command(&map_, set_data, "points", point_collection("middle")))
	last := start(command(&map_, set_data, "points", point_collection("last")))
	_, first_err := reply_waiter_wait(first)
	testing.expect(t, first_err == nil)
	_, middle_err := reply_waiter_wait(middle)
	done_or_cancelled(t, middle_err)
	_, last_err := reply_waiter_wait(last)
	testing.expect(t, last_err == nil)

	// A URL replaces what still waits, and the removal of the source what is
	// being built.
	building := start(command(&map_, set_data, "points", point_collection("building")))
	waiting := start(command(&map_, set_data, "points", point_collection("waiting")))
	wait(command(&map_, mln_runtime.map_set_geojson_source_url, "points", "fixture://points.geojson"))
	removed := start(command(&map_, mln_runtime.map_remove_style_source, "points"))
	_, building_err := reply_waiter_wait(building)
	done_or_cancelled(t, building_err)
	_, waiting_err := reply_waiter_wait(waiting)
	done_or_cancelled(t, waiting_err)
	_, removed_err := reply_waiter_wait(removed)
	expect_ok(removed_err)
}

@(test)
actor__style__synchronous_tiling_installs_data_before_the_next_command :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_add_style_source_json, "points", EMPTY_GEOJSON_SOURCE))
	wait(
		command(
			&map_,
			mln_runtime.map_set_style_source_options,
			"points",
			mln_builtins.Source_Options{synchronous_tiling = true},
		),
	)
	installed := atomic_create(0)
	defer support.arc_release(installed)
	Captures :: struct {
		seen: ^Shared_Atomic(int), // Strong.
	}
	callback := support.task_make(
		Captures{support.arc_clone(installed)},
		proc(c_: ^Captures, result: mln_runtime.Reply_Result(mln_runtime.Applied)) {
			expect_ok(result.err)
			atomic_add(c_.seen, 1)
		},
		proc(c_: ^Captures) {support.arc_release(c_.seen)},
	)
	expect_ok(
		mln_runtime.map_set_geojson_source_data(
			&map_,
			"points",
			point_collection("now"),
			mln_runtime.reply_callback(callback),
		),
	)
	// A query after the data sees it completed, since nothing waited.
	delete(wait(command(&map_, mln_runtime.map_style_sources_json)))
	testing.expect_value(t, atomic_load(installed), 1)
}

// Free it with `mln_style.bitmap_image_destroy`, or give it away.
image :: proc(width, height: u32) -> mln_style.Premultiplied_Image {
	return mln_style.bitmap_image_make(mln_style.Premultiplied, {width, height})
}

corners :: proc(offset: f64) -> [4]mln_style.Lat_Lng {
	corner :: proc(latitude, longitude: f64) -> mln_style.Lat_Lng {
		lat_lng, err := mln_style.lat_lng_make(latitude, longitude)
		expect_ok(err)
		return lat_lng
	}
	return {corner(1.0, 2.0 + offset), corner(1.0, 3.0 + offset), corner(0.0, 3.0 + offset), corner(0.0, 2.0 + offset)}
}

// `mln_runtime.map_update_image_source` without its allocator, for `command`.
update_image_source :: proc(
	map_: ^mln_runtime.Map,
	source_id: string,
	coordinates: Maybe([4]mln_style.Lat_Lng),
	content: Maybe(mln_builtins.Image_Source_Content),
	reply: mln_runtime.Reply(mln_runtime.Applied),
) -> mln_style.Error {
	return mln_runtime.map_update_image_source(map_, source_id, coordinates, content, reply)
}

@(test)
actor__style__image_sources_take_corners_images_and_urls :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	expect_source :: proc(t: ^testing.T, map_: ^mln_runtime.Map, expected: string, loc := #caller_location) {
		source, ok := source_json(map_, "image", loc)
		testing.expect(t, ok, loc = loc)
		testing.expectf(
			t,
			serde_json.value_equal(source, json_of(expected, loc)),
			"%v, expected %s",
			source,
			expected,
			loc = loc,
		)
	}
	add_source := mln_runtime.map_add_style_source_json
	source := `{"type":"image","coordinates":[[2.0,1.0],[3.0,1.0],[3.0,0.0],[2.0,0.0]]}`
	wait(command(&map_, add_source, "image", source))
	expect_source(t, &map_, source)

	url :: proc() -> mln_builtins.Image_Source_Content {
		return strings.clone("fixture://image.png")
	}
	wait(command(&map_, update_image_source, "image", corners(4.0), url()))
	expect_source(
		t,
		&map_,
		`{"type":"image","url":"fixture://image.png","coordinates":[[6.0,1.0],[7.0,1.0],[7.0,0.0],[6.0,0.0]]}`,
	)
	// An image replaces the URL, and the corners stay.
	wait(command(&map_, update_image_source, "image", nil, mln_builtins.Image_Source_Content(image(1, 1))))
	expect_source(t, &map_, `{"type":"image","coordinates":[[6.0,1.0],[7.0,1.0],[7.0,0.0],[6.0,0.0]]}`)

	wait(command(&map_, add_source, "geojson", EMPTY_GEOJSON_SOURCE))
	wrong := wait_err(command(&map_, update_image_source, "geojson", corners(0.0), url()))
	expect_err(t, wrong, .Invalid_Argument, `source "geojson" is not an image source`)
	expect_kind(t, wait_err(command(&map_, update_image_source, "missing", nil, nil)), .Not_Found)
}

@(test)
actor__style__layers_move_below_their_before_layer :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	add_layer_json := mln_runtime.map_add_style_layer_json
	move_layer := mln_runtime.map_move_style_layer
	wait(command(&map_, mln_runtime.map_add_style_source_json, "points", EMPTY_GEOJSON_SOURCE))
	wait(command(&map_, add_layer_json, `{"id":"paper","type":"background"}`, nil))
	wait(command(&map_, add_layer_json, `{"id":"dots","type":"circle","source":"points"}`, nil))
	wait(command(&map_, move_layer, "dots", "paper"))
	wait(command(&map_, move_layer, "paper", "paper"))
	layers := wait(command(&map_, mln_runtime.map_style_layers))
	defer {
		support.destroy_list(&layers, mln_engine.layer_info_destroy)
	}
	if testing.expectf(t, len(layers) == 2, "%v", layers) {
		dots, paper := layers[0], layers[1]
		testing.expect_value(t, dots.id, "dots")
		testing.expect_value(t, paper.id, "paper")
		testing.expect_value(t, dots.layer_type, "circle")
		testing.expect_value(t, dots.source_id, "points")
		testing.expect(t, dots.visible)
		testing.expect_value(t, dots.source_layer, nil)
		testing.expect_value(t, dots.min_zoom, nil)
		testing.expect_value(t, dots.max_zoom, nil)
		testing.expect_value(t, paper.source_id, nil)
	}
	missing := wait_err(command(&map_, move_layer, "dots", "absent"))
	testing.expect(t, missing != nil && missing.message == `before_layer_id "absent" does not exist`)
}

@(test)
actor__style__style_images_keep_what_they_were_set_with :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	stretch := mln_style.Image_Stretch{0.0, 1.0}
	stretch_x := make(mln_style.Image_Stretches)
	append(&stretch_x, stretch)
	marker, marker_err := mln_style.style_image_make(
		strings.clone("marker"),
		image(2, 1),
		2.0,
		true,
		stretch_x,
		make(mln_style.Image_Stretches),
		nil,
		nil,
		nil,
	)
	expect_ok(marker_err)
	marker.keep_unused = true
	wait(command(&map_, mln_runtime.map_set_style_image, marker))
	read := wait(command(&map_, mln_runtime.map_style_image, "marker"))
	if testing.expect(t, read != nil) {
		testing.expect_value(t, read.pixel_ratio, 2.0)
		testing.expect(t, read.sdf)
		testing.expect(t, read.keep_unused)
		testing.expectf(t, len(read.stretch_x) == 1 && read.stretch_x[0] == stretch, "%v", read.stretch_x)
	}
	support.arc_release(read)
	wait(command(&map_, mln_runtime.map_remove_style_image, "marker"))
	testing.expect(t, wait(command(&map_, mln_runtime.map_style_image, "marker")) == nil)
	missing := wait_err(command(&map_, mln_runtime.map_remove_style_image, "marker"))
	expect_err(t, missing, .Not_Found, `style image "marker" does not exist`)
}

@(test)
actor__style__a_layer_move_publishes_one_render_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	wait(command(&map_, mln_runtime.map_add_style_layer_json, `{"id":"a","type":"background"}`, nil))
	wait(command(&map_, mln_runtime.map_add_style_layer_json, `{"id":"b","type":"background"}`, nil))
	before := snapshot_update_generation(&map_)
	moved := wait(command(&map_, mln_runtime.map_move_style_layer, "a", nil))
	testing.expect_value(t, moved.render_update_generation, before + 1)
	testing.expect_value(t, snapshot_update_generation(&map_), before + 1)
}

@(test)
actor__style__a_command_inside_a_group_names_the_update_that_its_end_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	add_layer_json := mln_runtime.map_add_style_layer_json
	end_group := mln_runtime.map_end_command_group
	before := snapshot_update_generation(&map_)
	wait(command(&map_, mln_runtime.map_begin_command_group))
	wait(command(&map_, mln_runtime.map_begin_command_group))
	added := wait(command(&map_, add_layer_json, `{"id":"a","type":"background"}`, nil))
	testing.expect_value(t, added.render_update_generation, before + 1)
	testing.expect_value(t, wait(command(&map_, end_group)).render_update_generation, before + 1)
	testing.expect_value(t, snapshot_update_generation(&map_), before)
	wait(command(&map_, add_layer_json, `{"id":"b","type":"background"}`, nil))
	testing.expect_value(t, wait(command(&map_, end_group)).render_update_generation, before + 1)
	testing.expect_value(t, snapshot_update_generation(&map_), before + 1)
}

// A root property command changes the style that the map's snapshot shows
// once it completes.
@(test)
actor__style__a_root_property_changes_the_view_that_the_snapshot_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_, map_ := styled_map()
	defer test_runtime_destroy(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// Takes ownership of `projection`.
	expect_view :: proc(
		t: ^testing.T,
		map_: ^mln_runtime.Map,
		globe: bool,
		projection: mln_engine.View_Projection,
		loc := #caller_location,
	) {
		projection := projection
		defer mln_engine.view_projection_destroy(&projection)
		shown := snapshot(map_, loc)
		defer mln_engine.map_snapshot_destroy(&shown)
		testing.expect_value(t, shown.globe_rendering, globe, loc = loc)
		testing.expectf(
			t,
			mln_engine.view_projection_equal(&shown.view.projection, &projection),
			"%v",
			shown.view.projection,
			loc = loc,
		)
	}
	set_root := mln_runtime.map_set_style_root_property
	expect_view(t, &map_, false, mln_engine.view_projection_mercator())

	wait(command(&map_, set_root, "projection", `{"type":"globe"}`))
	expect_view(t, &map_, true, mln_engine.view_projection_vertical_perspective())
	projection := wait(command(&map_, mln_runtime.map_style_root_property, "projection"))
	defer delete(projection.? or_else "")
	testing.expect_value(t, projection, `{"type":"globe"}`)

	settings := mln_engine.Camera_Settings_Options {
		globe_pan_mode = .Trackball,
	}
	wait(command(&map_, mln_runtime.map_set_camera_settings, &settings))
	{
		shown := snapshot(&map_)
		defer mln_engine.map_snapshot_destroy(&shown)
		testing.expect_value(t, shown.camera_settings.globe_pan_mode, mln_engine.Globe_Pan_Mode.Trackball)
	}

	wait(command(&map_, set_root, "projection", "null"))
	{
		shown := snapshot(&map_)
		defer mln_engine.map_snapshot_destroy(&shown)
		testing.expect(t, !shown.globe_rendering)
	}
	expect_kind(t, wait_err(command(&map_, set_root, "layers", "[]")), .Invalid_Argument)
}
