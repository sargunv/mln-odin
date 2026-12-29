#+test
#+private file
package mln_facade_tests_integration

// The feature state that a map keeps, and its way to the frames and the
// rendered queries.

import "core:testing"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_style "mln:style"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

SIZE :: mln_style.Size {
	width  = 64,
	height = 64,
}
RED :: [4]u8{255, 0, 0, 255}
GREEN :: [4]u8{0, 255, 0, 255}

// Point 1 off to the east, and point 2 at the center, green while selected
// and red otherwise.
POINTS_STYLE :: `{"version":8,"transition":{"duration":0},"sources":{"points":{"type":"geojson","data":{"type":"FeatureCollection","features":[{"type":"Feature","id":1,"properties":{},"geometry":{"type":"Point","coordinates":[30,0]}},{"type":"Feature","id":2,"properties":{},"geometry":{"type":"Point","coordinates":[0,0]}}]}}},"layers":[{"id":"points","type":"circle","source":"points","paint":{"circle-radius":20,"circle-color":["case",["boolean",["feature-state","selected"],false],"#00ff00","#ff0000"]}}]}`

// Free it with `mln_engine.feature_state_selector_destroy`.
@(require_results)
point :: proc(id: u64) -> mln_rs.Feature_State_Selector {
	return mln_engine.feature_state_selector_feature("points", id)
}

// Free it with `mln_style.sorted_map_destroy`, or give it to a map.
@(require_results)
selected :: proc() -> mln_rs.Feature_State {
	return feature_state_of({"selected"})
}

// Free it with `still_map_destroy`.
@(require_results)
continuous_map :: proc() -> Still_Map {
	options := still_options_default()
	options.size = SIZE
	options.mode = .Continuous
	return still_map_make(options)
}

// Renders one frame, whether or not the map changed.
render :: proc(t: ^testing.T, map_: ^Still_Map, loc := #caller_location) {
	result := still_map_frame_with(map_, .Force)
	defer mln_engine.frame_result_destroy(&result)
	testing.expect_value(t, result.disposition, mln_engine.Frame_Disposition.Rendered, loc)
}

// The state of the features drawn at the center in the map's last frame. The
// caller owns the list and the states.
@(require_results)
center_states :: proc(map_: ^Still_Map) -> []mln_rs.Feature_State {
	center := mln_rs.Rendered_Query_Geometry(mln_engine.Screen_Coordinate{32.0, 32.0})
	options: mln_rs.Rendered_Query_Options
	features := still_map_query(map_, &center, &options)
	defer tile_features_destroy(&features)
	states := make([dynamic]mln_rs.Feature_State, 0, len(features))
	for &feature in features {
		append(&states, feature.state)
		feature.state = {}
	}
	return states[:]
}

// Checks that one feature is drawn at the center, with the state `expected`.
// Takes ownership of `expected`.
expect_center_state :: proc(t: ^testing.T, map_: ^Still_Map, expected: mln_rs.Feature_State, loc := #caller_location) {
	expected := expected
	defer mln_style.sorted_map_destroy(&expected)
	states := center_states(map_)
	defer {
		for &state in states {
			mln_style.sorted_map_destroy(&state)
		}
		delete(states, context.allocator)
	}
	if testing.expect_value(t, len(states), 1, loc) {
		testing.expect(
			t,
			mln_style.sorted_map_equal(&states[0], &expected, mln_style.feature_value_equal),
			"the state of the feature at the center",
			loc = loc,
		)
	}
}

// Gives the point `id` the state `selected`.
select :: proc(map_: ^Still_Map, id: u64, loc := #caller_location) {
	selector := point(id)
	defer mln_engine.feature_state_selector_destroy(&selector)
	_, err := mln_engine.map_set_feature_state(&map_.map_, &selector, selected())
	expect_ok(err, loc)
}

// Removes the state of the point `id`.
deselect :: proc(map_: ^Still_Map, id: u64, loc := #caller_location) {
	selector := point(id)
	defer mln_engine.feature_state_selector_destroy(&selector)
	_, err := mln_engine.map_remove_feature_state(&map_.map_, &selector)
	expect_ok(err, loc)
}

@(test)
feature_state__a_frame_shows_and_queries_the_state_of_the_update_it_renders :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := continuous_map()
	defer still_map_destroy(&map_)
	still_map_load_json(&map_, POINTS_STYLE)
	// Set before the source first renders.
	select(&map_, 1)
	frame_result_destroy(still_map_settle_forced(&map_))
	testing.expect_value(t, still_map_image_center(&map_), RED)
	expect_center_state(t, &map_, feature_state_of({}))

	// The state moves to the center point. A rendered query reads the last
	// frame, so it sees the move once a frame renders it.
	deselect(&map_, 1)
	select(&map_, 2)
	expect_center_state(t, &map_, feature_state_of({}))
	render(t, &map_)
	testing.expect_value(t, still_map_image_center(&map_), GREEN)
	expect_center_state(t, &map_, selected())

	// A command group holds the update, and the state with it.
	mln_engine.map_begin_command_group(&map_.map_)
	deselect(&map_, 2)
	render(t, &map_)
	testing.expect_value(t, still_map_image_center(&map_), GREEN)
	expect_ok(mln_engine.map_end_command_group(&map_.map_))
	render(t, &map_)
	testing.expect_value(t, still_map_image_center(&map_), RED)
	expect_center_state(t, &map_, feature_state_of({}))

	// Renderer data cleared takes the state with it, and the next frame
	// gives it again.
	select(&map_, 2)
	render(t, &map_)
	mln_engine.map_clear_data(&map_.map_)
	frame_result_destroy(still_map_settle_forced(&map_))
	testing.expect_value(t, still_map_image_center(&map_), GREEN)
}

@(test)
feature_state__a_kept_source_loses_the_state_of_a_removed_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_metal(t, has_metal_device()) do return
	map_ := continuous_map()
	defer still_map_destroy(&map_)
	still_map_load_json(&map_, POINTS_STYLE)
	select(&map_, 2)
	frame_result_destroy(still_map_settle_forced(&map_))
	testing.expect_value(t, still_map_image_center(&map_), GREEN)

	// No frame renders between the removal and the new source, so the
	// renderer keeps the source that it drew under the ID.
	style, style_err := serde_json.from_str(POINTS_STYLE)
	defer serde_json.value_destroy(&style)
	if !testing.expect(t, style_err == nil, "the style's JSON") do return
	sources, _ := serde_json.value_get(style, "sources")
	source, _ := serde_json.value_get(sources, "points")
	source_json := serde_json.to_string(source)
	defer delete(source_json)
	layers, _ := serde_json.value_get(style, "layers")
	layer_json := serde_json.to_string(layers.(serde_json.Array)[0])
	defer delete(layer_json)
	expect_ok(mln_engine.map_remove_style_layer(&map_.map_, "points"))
	expect_ok(mln_engine.map_remove_style_source(&map_.map_, "points"))
	expect_ok(mln_engine.map_add_style_source_json(&map_.map_, "points", source_json))
	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer_json, nil))
	frame_result_destroy(still_map_settle_forced(&map_))
	testing.expect_value(t, still_map_image_center(&map_), RED)

	// So does a style load.
	select(&map_, 2)
	render(t, &map_)
	testing.expect_value(t, still_map_image_center(&map_), GREEN)
	still_map_load_json(&map_, POINTS_STYLE)
	frame_result_destroy(still_map_settle_forced(&map_))
	testing.expect_value(t, still_map_image_center(&map_), RED)
}
