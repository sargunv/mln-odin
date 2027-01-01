#+test
#+private file
package mln_facade_tests_integration

// Symbol placement in a continuous map: it runs again when something it places
// from changes, and only then, and the symbols it hides fade out, draw nothing
// once hidden, and draw again once it shows them.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
import mln_rs "mln:facade"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support/testkit"
import geojson "mln:third_party/geojson"

// A white icon 16 pixels a side. Free it with `mln_style.style_image_destroy`,
// or give it to a style.
@(require_results)
marker :: proc() -> mln_style.Style_Image {
	return plain_style_image("marker", {16, 16}, {255, 255, 255, 255})
}

// All rendered features across the 256×256 viewport, optionally restricted to `layer_id`.
@(require_results)
visible_symbols :: proc(map_: ^Display, layer_id: Maybe(string)) -> int {
	view := mln_rs.Rendered_Query_Geometry(
		mln_engine.Rendered_Query_Geometry_Box{min = {0.0, 0.0}, max = {256.0, 256.0}},
	)
	layer_ids: Maybe([dynamic]string)
	if id, ok := layer_id.?; ok {
		layer_ids = owned_strings({id})
	}
	options := mln_engine.rendered_query_options_make(layer_ids, nil)
	defer mln_engine.rendered_query_options_destroy(&options)
	features := still_map_query(map_, &view, &options)
	defer tile_features_destroy(&features)
	return len(features)
}

// Settles the map, for a test that ignores the frames.
settle :: proc(map_: ^Display, loc := #caller_location) {
	render_frame_statuses_destroy(display_settle(map_, loc = loc))
}

set_property :: proc(map_: ^mln_rs.Map, layer, name, json_: string, loc := #caller_location) {
	expect_ok(mln_engine.map_set_style_layer_property(map_, layer, name, json_), loc)
}

add_layer :: proc(map_: ^Display, layer: string, before: Maybe(string) = nil, loc := #caller_location) {
	expect_ok(mln_engine.map_add_style_layer_json(&map_.map_, layer, before), loc)
}

// A sprite that asks for a frame after each.
Marker :: struct {}

marker_instance_type := mln_plugin.Sprite_Instance_Type(Marker) {
	render = proc(_self: ^Marker, cx: ^mln_plugin.Sprite_Render_Cx) -> mln_plugin.Error {
		mln_plugin.sprite_render_cx_request_repaint(cx)
		return mln_plugin.sprite_render_cx_write_pixels(cx, {255, 255, 255, 255})
	},
}

marker_plugin_type := mln_plugin.Sprite_Plugin_Type(Marker, Marker) {
	name = "marker",
	instance_type = &marker_instance_type,
	prepare = proc(
		_plugin: ^Marker,
		_request: ^mln_plugin.Sprite_Request,
		_allocator: runtime.Allocator,
	) -> (
		mln_plugin.Prepared_Sprite,
		mln_plugin.Error,
	) {
		return mln_plugin.Prepared_Sprite_Render{info = {width = 1, height = 1, pixel_ratio = 1.0}}, nil
	},
	create_instance = proc(
		_plugin: ^Marker,
		_info: mln_plugin.Style_Image_Info,
		_recipe: []u8,
	) -> (
		Marker,
		mln_plugin.Error,
	) {
		return {}, nil
	},
}

@(test)
symbol_placement__an_animated_icon_only_requests_frames_while_on_screen :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := mln_engine.registry_builder_make()
	expect_ok(mln_builtins.register_builtins(&builder))
	testing.expect(t, mln_engine.registry_builder_add_sprite_plugin(&builder, Marker{}, &marker_plugin_type) == nil)
	options := still_options_default()
	options.registry = mln_engine.registry_builder_build(builder)
	map_ := display_make(options)
	defer display_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "sprite": [{"id":"status","org.maplibre.mlnrs:type":"marker","org.maplibre.mlnrs:assets":{"live":{}}}],
        "sources": {"point":{"type":"geojson","data":{"type":"Point","coordinates":[120,0]}}},
        "layers": [{"id":"icon","type":"symbol","source":"point",
            "layout":{"icon-image":"status:live","icon-allow-overlap":true}}]
    }`,
	)
	// At zoom zero the same tile stays in view throughout.
	render_frame_statuses_destroy(
		display_frames_until(
			&map_,
			0,
			proc(_: []mln_engine.Map_Event) -> bool {return false},
			proc(status: ^mln_engine.Render_Frame_Status) -> bool {return status.mode == .Full},
		),
	)
	Case :: struct {
		longitude: f64,
		animating: bool,
	}
	for c in ([?]Case{{0.0, false}, {120.0, true}, {0.0, false}}) {
		still_map_jump(&map_, {center = ll(0.0, c.longitude)})
		// Lets placement finish fading symbols before it checks animation demand.
		for {
			still_map_advance(&map_, time.Second)
			result, maybe_status := display_frame(&map_, .Force)
			defer display_frame_destroy(result, maybe_status)
			status, rendered := maybe_status.?
			if rendered && !status.placement_changed && status.mode == .Full {
				testing.expectf(t, status.needs_repaint == c.animating, "center longitude %v", c.longitude)
				break
			}
		}
	}
}

// Collisions

GROUPS :: "org.maplibre.mlnrs:symbol-collision-groups"

// A continuous 256 by 256 map of `count` icons `spacing` degrees of
// longitude apart from (5, 5), each with its own sort key, centered on
// (5, 5) at zoom 4. Free it with `display_destroy`.
@(require_results)
colliding_icons :: proc(count: int, spacing: f64) -> Display {
	builder := mln_engine.registry_builder_make()
	expect_ok(mln_builtins.register_builtins(&builder))
	mln_engine.registry_builder_enable_experimental_style(&builder)
	options := still_options_default()
	options.registry = mln_engine.registry_builder_build(builder)
	map_ := display_make(options)
	style := strings.builder_make()
	defer strings.builder_destroy(&style)
	strings.write_string(
		&style,
		`{
        "version": 8,
        "sources": {
            "points": {"type": "geojson", "maxzoom": 0, "data": {"type": "FeatureCollection", "features": [`,
	)
	for i in 0 ..< count {
		if i > 0 {
			strings.write_string(&style, ",")
		}
		fmt.sbprintf(
			&style,
			`{{
                "type": "Feature",
                "properties": {{"rank": %d}},
                "geometry": {{"type": "Point", "coordinates": [%s, 5.0]}}
            }}`,
			i,
			number(5.0 + f64(i) * spacing),
		)
	}
	strings.write_string(
		&style,
		`]}}
        },
        "layers": [{
            "id": "symbols",
            "type": "symbol",
            "source": "points",
            "layout": {"symbol-sort-key": ["get", "rank"], "icon-image": "marker"}
        }]
    }`,
	)
	still_map_load_json(&map_, strings.to_string(style))
	expect_ok(mln_engine.map_set_style_image(&map_.map_, marker()))
	still_map_jump(&map_, {center = ll(5.0, 5.0), zoom = 4.0})
	return map_
}

// A symbol that a camera change makes collide fades out, and draws again
// as it was once the change is undone.
@(test)
symbol_placement__a_colliding_symbol_fades_out_and_reappears :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := colliding_icons(2, 0.5)
	defer display_destroy(&map_)
	still_map_jump(&map_, {center = ll(5.0, 5.25), zoom = 4.9})

	settle(&map_)
	initial := visible_symbols(&map_, "symbols")
	testing.expectf(t, initial == 2, "initial: %d", initial)
	initial_image := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&initial_image)

	// Zooming out makes the two icons collide: the lower-priority icon fades
	// out over multiple frames until only one symbol remains visible.
	still_map_jump(&map_, {zoom = 4.1})
	colliding := display_settle(&map_)
	defer render_frame_statuses_destroy(colliding)
	left := visible_symbols(&map_, "symbols")
	testing.expectf(t, left == 1, "the map went idle with both symbols visible: %d", left)
	fade_out := false
	for status in colliding {
		if status.mode == .Full && status.placement_changed && status.needs_repaint {
			fade_out = true
			break
		}
	}
	testing.expect(t, fade_out, "the colliding symbol didn't fade out")

	still_map_jump(&map_, {zoom = 4.9})
	settle(&map_)
	reappeared := visible_symbols(&map_, "symbols")
	testing.expectf(t, reappeared == 2, "reappeared: %d", reappeared)
	image := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect(
		t,
		mln_style.bitmap_image_equal(&image, &initial_image),
		"the reappeared frame differs from the initial one",
	)
}

// A layer whose every symbol another layer hides draws again once that
// layer is hidden.
@(test)
symbol_placement__a_fully_hidden_layer_can_reappear :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := colliding_icons(256, 0.0)
	defer display_destroy(&map_)
	settle(&map_)
	initial := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&initial)
	testing.expect_value(t, visible_symbols(&map_, "symbols"), 1)

	add_layer(&map_, `{"id": "blocker", "type": "symbol", "source": "points", "layout": {"icon-image": "marker"}}`)
	settle(&map_)
	testing.expect_value(t, visible_symbols(&map_, "symbols"), 0)
	testing.expect_value(t, visible_symbols(&map_, "blocker"), 1)
	blocked := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&blocked)
	testing.expect(
		t,
		mln_style.bitmap_image_equal(&blocked, &initial),
		"the blocker draws otherwise than the layer it hides",
	)

	set_property(&map_.map_, "blocker", "visibility", `"none"`)
	settle(&map_)
	testing.expect_value(t, visible_symbols(&map_, "symbols"), 1)
	again := still_map_image(&map_)
	defer mln_style.bitmap_image_destroy(&again)
	testing.expect(t, mln_style.bitmap_image_equal(&again, &initial), "the layer draws otherwise once it shows again")
}

// Settles the map, and checks how many symbols each of `layers` shows.
expect_shown :: proc(
	t: ^testing.T,
	map_: ^Display,
	layers: [$N]string,
	expected: [N]int,
	message: string,
	loc := #caller_location,
) {
	settle(map_, loc)
	shown: [N]int
	for layer, i in layers {
		shown[i] = visible_symbols(map_, layer)
	}
	testing.expectf(t, shown == expected, "%s: %v shows %v, expected %v", message, layers, shown, expected, loc = loc)
}

// Layers collide where they share a collision group, a layer that sets
// none shares the default one, and placement runs again when a layer's
// groups change.
@(test)
symbol_placement__layers_collide_where_they_share_a_collision_group :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := colliding_icons(256, 0.0)
	defer display_destroy(&map_)
	add_layer(
		&map_,
		`{
        "id": "pins",
        "type": "symbol",
        "source": "points",
        "layout": {"icon-image": "marker", "` +
		GROUPS +
		`": ["pins"]}
    }`,
	)
	layers := [2]string{"pins", "symbols"}
	// Each layer's icons still collide with each other.
	expect_shown(t, &map_, layers, {1, 1}, "the layers share no group")

	set_property(&map_.map_, "symbols", GROUPS, `["labels", "pins"]`)
	expect_shown(t, &map_, layers, {1, 0}, "the layers share a group")

	set_property(&map_.map_, "pins", GROUPS, "null")
	expect_shown(t, &map_, layers, {1, 1}, "the upper layer is back in the default group")

	set_property(&map_.map_, "symbols", GROUPS, "null")
	expect_shown(t, &map_, layers, {1, 0}, "both layers are in the default group")

	set_property(&map_.map_, "symbols", GROUPS, "[]")
	expect_shown(t, &map_, layers, {1, 256}, "a layer in no group collides with nothing")

	set_property(&map_.map_, "symbols", GROUPS, `["default"]`)
	expect_shown(t, &map_, layers, {1, 0}, `explicit "default" collides with an unmodified layer`)

	set_property(&map_.map_, "pins", GROUPS, `["pins"]`)
	set_property(&map_.map_, "symbols", GROUPS, "null")
	add_layer(
		&map_,
		`{
        "id": "both",
        "type": "symbol",
        "source": "points",
        "layout": {"icon-image": "marker", "` +
		GROUPS +
		`": ["default", "pins"]}
    }`,
	)
	expect_shown(t, &map_, layers, {0, 0}, `["default", "pins"] collides with both unmodified layers and "pins"`)
	testing.expect_value(t, visible_symbols(&map_, "both"), 1)
}

// Zoom and `global-state` expressions in `symbol-collision-groups` re-place
// symbols when the zoom or global state changes, and fall back to the default
// group when runtime evaluation fails.
@(test)
symbol_placement__collision_group_expressions_re_place_on_zoom_and_global_state_changes :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := colliding_icons(1, 0.0)
	defer display_destroy(&map_)
	add_layer(
		&map_,
		`{
        "id": "pins",
        "type": "symbol",
        "source": "points",
        "layout": {"icon-image": "marker", "` +
		GROUPS +
		`": ["pins"]}
    }`,
	)
	add_layer(
		&map_,
		`{
        "id": "dynamic",
        "type": "symbol",
        "source": "points",
        "layout": {
            "icon-image": "marker",
            "` +
		GROUPS +
		`": ["step", ["zoom"], ["literal", ["pins"]], 5, ["literal", ["default"]]]
        }
    }`,
	)
	set_global_state :: proc(map_: ^Display, json_: string, loc := #caller_location) {
		expect_ok(mln_engine.map_set_global_state_property(&map_.map_, "groups", json_), loc)
	}
	layers := [3]string{"dynamic", "pins", "symbols"}

	expect_shown(t, &map_, layers, {1, 0, 1}, `at zoom 4, dynamic is in "pins"`)

	still_map_jump(&map_, {zoom = 6.0})
	expect_shown(t, &map_, layers, {1, 1, 0}, `at zoom 6, dynamic switches to "default"`)

	set_property(&map_.map_, "dynamic", GROUPS, `["global-state", "groups"]`)
	expect_shown(t, &map_, layers, {1, 1, 0}, `unset global-state falls back to "default"`)

	set_global_state(&map_, `["pins"]`)
	expect_shown(t, &map_, layers, {1, 0, 1}, `global-state switches dynamic to "pins"`)

	set_global_state(&map_, `["default", "pins"]`)
	expect_shown(t, &map_, layers, {1, 0, 0}, "global-state puts dynamic in both groups")

	set_global_state(&map_, "[]")
	expect_shown(t, &map_, layers, {1, 1, 1}, "global-state [] disables collisions for dynamic")

	set_global_state(&map_, "123")
	expect_shown(t, &map_, layers, {1, 1, 0}, `invalid global-state type falls back to "default"`)
}

// Layers that differ only in their collision groups place apart, each in
// its own groups.
@(test)
symbol_placement__layers_alike_but_for_their_collision_groups_place_apart :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := colliding_icons(1, 0.0)
	defer display_destroy(&map_)
	layer :: proc(id, group: string) -> string {
		return fmt.tprintf(
			`{{"id": "%s", "type": "symbol", "source": "points", "layout": {{"icon-image": "marker", "%s": ["%s"]}}}}`,
			id,
			GROUPS,
			group,
		)
	}
	// Under them, a layer in the lower one's group alone.
	add_layer(&map_, layer("lower", "a"), "symbols")
	add_layer(&map_, layer("upper", "b"))
	set_property(&map_.map_, "symbols", GROUPS, `["b"]`)
	settle(&map_)
	testing.expect_value(t, visible_symbols(&map_, "upper"), 1)
	lower := visible_symbols(&map_, "lower")
	testing.expectf(t, lower == 1, "the lower layer shares no group with the upper: %d", lower)
	middle := visible_symbols(&map_, "symbols")
	testing.expectf(t, middle == 0, "the middle layer shares the upper layer's group: %d", middle)
}

// What placement reads

// The JSON of `points`. In temp memory.
@(require_results)
points_json :: proc(coordinates: [][2]f64) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, `{"type": "FeatureCollection", "features": [`)
	for coordinate, id in coordinates {
		if id > 0 {
			strings.write_string(&b, ",")
		}
		fmt.sbprintf(
			&b,
			`{{
                "type": "Feature",
                "id": %d,
                "properties": {{}},
                "geometry": {{"type": "Point", "coordinates": [%s, %s]}}
            }}`,
			id,
			number(coordinate[0]),
			number(coordinate[1]),
		)
	}
	strings.write_string(&b, "]}")
	return strings.to_string(b)
}

// A `FeatureCollection` of points at `coordinates` (longitude, latitude),
// with their indexes as their ids. Free it with `geojson.geo_json_destroy`, or
// give it to a source.
@(require_results)
points :: proc(coordinates: [][2]f64) -> geojson.Geo_Json {
	data, err := mln_rs.parse_geojson(points_json(coordinates))
	expect_ok(err)
	return data
}

// A continuous map of icons, from two sources, over circles from a third.
// Paint properties don't transition, so only placement and its fades keep
// the map drawing. Free it with `display_destroy`.
@(require_results)
labels_and_vehicles :: proc() -> Display {
	map_ := display_make(still_options_default())
	source :: proc(coordinates: [][2]f64) -> string {
		return fmt.tprintf(`{{"type": "geojson", "data": %s}}`, points_json(coordinates))
	}
	style := strings.concatenate(
		{
			`{
        "version": 8,
        "transition": {"duration": 0},
        "sources": {
            "labels": `,
			source({{4.0, 5.0}, {6.0, 5.0}}),
			`,
            "more-labels": `,
			source({{5.0, 4.0}}),
			`,
            "vehicles": `,
			source({{5.0, 6.0}, {4.0, 4.0}}),
			`
        },
        "layers": [
            {"id": "vehicles", "type": "circle", "source": "vehicles",
             "paint": {"circle-color": ["case", ["boolean", ["feature-state", "hover"], false], "red", "blue"]}},
            {"id": "labels", "type": "symbol", "source": "labels", "layout": {"icon-image": "marker"}},
            {"id": "more-labels", "type": "symbol", "source": "more-labels", "layout": {"icon-image": "marker"}}
        ]
    }`,
		},
		context.temp_allocator,
	)
	still_map_load_json(&map_, style)
	expect_ok(mln_engine.map_set_style_image(&map_.map_, marker()))
	settings := mln_engine.Camera_Settings_Options {
		bearing = mln_rs.Bearing_Limit(mln_engine.Bearing_Limit_Free{}),
	}
	expect_ok(mln_engine.map_set_camera_settings(&map_.map_, &settings))
	still_map_jump(&map_, {center = ll(5.0, 5.0), zoom = 4.0})
	return map_
}

// Settles the map with every symbol at the end of its fade: until a frame
// that it draws unasked, well after the last, places nothing and asks for
// no frames. A change made next finds no placement to finish.
settle_placed :: proc(map_: ^Display) {
	settle(map_)
	for _ in 0 ..< 100 {
		before := display_event_count(map_)
		still_map_advance(map_, time.Second)
		result, drawn := display_frame(map_, .Force)
		defer display_frame_destroy(result, drawn)
		status, rendered := drawn.?
		fmt.assertf(rendered, "a forced frame renders")
		if !status.placement_changed && !status.needs_repaint {
			return
		}
		render_frame_statuses_destroy(display_settle_since(map_, before))
	}
	fmt.assertf(false, "the map's placement didn't settle")
}

// A change to a map, by name.
Change :: struct {
	name:  string,
	apply: proc(map_: ^mln_rs.Map),
}

set_points :: proc(map_: ^mln_rs.Map, source_id: string, coordinates: [][2]f64) {
	expect_ok(mln_builtins.map_set_geojson_source_data(map_, source_id, points(coordinates)))
}

// Changes that no symbol's placement reads.
@(require_results)
changes_that_move_no_label :: proc() -> [4]Change {
	return {{"new data for the circles", proc(map_: ^mln_rs.Map) {
				set_points(map_, "vehicles", {{5.5, 6.0}, {4.5, 4.0}})
			}}, {"a circle paint property", proc(map_: ^mln_rs.Map) {
				set_property(map_, "vehicles", "circle-radius", "8")
			}}, {"a symbol paint property placement doesn't read", proc(map_: ^mln_rs.Map) {
				set_property(map_, "labels", "icon-opacity", "0.5")
			}}, {"a circle's feature state", proc(map_: ^mln_rs.Map) {
				selector := mln_engine.feature_state_selector_feature("vehicles", u64(0))
				defer mln_engine.feature_state_selector_destroy(&selector)
				_, err := mln_engine.map_set_feature_state(map_, &selector, feature_state_of({"hover"}))
				expect_ok(err)
			}}}
}

// Changes to what placement places from.
@(require_results)
changes_to_placement_inputs :: proc() -> [5]Change {
	return {{"the camera", proc(map_: ^mln_rs.Map) {
				camera := mln_engine.Camera_Options {
					bearing = 30.0,
				}
				mln_engine.map_jump_to(map_, &camera)
			}}, {"new data for the labels", proc(map_: ^mln_rs.Map) {
				set_points(map_, "labels", {{4.5, 5.0}, {6.0, 5.0}})
			}}, {"a symbol layer's icon-translate", proc(map_: ^mln_rs.Map) {
				set_property(map_, "labels", "icon-translate", "[10, 0]")
			}}, {"a symbol layer's visibility", proc(map_: ^mln_rs.Map) {
				set_property(map_, "more-labels", "visibility", `"none"`)
			}}, {"the symbol layers' order", proc(map_: ^mln_rs.Map) {
				edit, err := mln_engine.map_edit_loaded_style(map_)
				expect_ok(err)
				expect_ok(mln_style.style_move_layer(edit.style, "more-labels", "labels"))
			}}}
}

@(test)
symbol_placement__a_change_that_moves_no_label_asks_for_no_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	for change in changes_that_move_no_label() {
		map_ := labels_and_vehicles()
		defer display_destroy(&map_)
		settle_placed(&map_)
		change.apply(&map_.map_)
		frames := display_settle(&map_)
		defer render_frame_statuses_destroy(frames)
		placed, asked := false, false
		for status in frames {
			placed |= status.placement_changed
			asked |= status.mode == .Full && status.needs_repaint
		}
		testing.expectf(t, !placed, "%s: a placement ran", change.name)
		testing.expectf(t, !asked, "%s: the map asked for frames after loading", change.name)
	}
}

// Draws each frame that `map_` asks for until one places its symbols again.
place_again :: proc(map_: ^Display, loc := #caller_location) {
	since := display_event_count(map_)
	frames := display_frames_until(map_, since, nil, proc(status: ^mln_engine.Render_Frame_Status) -> bool {
			return status.placement_changed
		}, loc = loc)
	render_frame_statuses_destroy(frames)
}

@(test)
symbol_placement__a_change_to_what_placement_reads_places_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	for change in changes_to_placement_inputs() {
		fmt.eprintfln("case: %s", change.name)
		map_ := labels_and_vehicles()
		defer display_destroy(&map_)
		settle_placed(&map_)
		change.apply(&map_.map_)
		place_again(&map_)
	}
}

// The tiles of zoom 4 stay after the map shows zoom 5's, held while their
// symbols fade out over the next two placements, which run although
// nothing placement reads changes in between.
@(test)
symbol_placement__tiles_held_for_their_fade_let_the_map_go_idle :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := labels_and_vehicles()
	defer display_destroy(&map_)
	settle_placed(&map_)
	still_map_jump(&map_, {zoom = 5.0})
	frames := display_settle(&map_)
	defer render_frame_statuses_destroy(frames)
	placements := 0
	for status in frames {
		placements += int(status.placement_changed)
	}
	testing.expectf(t, placements >= 2, "%d placements", placements)
}

// With no symbols to place, each frame commits the empty placement: the
// tiles of zoom 4 are held for the two frames after the map shows zoom
// 5's, and the map goes idle.
@(test)
symbol_placement__tiles_held_with_no_symbols_to_place_let_the_map_go_idle :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := labels_and_vehicles()
	defer display_destroy(&map_)
	for layer in ([2]string{"labels", "more-labels"}) {
		set_property(&map_.map_, layer, "visibility", `"none"`)
	}
	settle(&map_)
	still_map_jump(&map_, {zoom = 5.0})
	settle(&map_)
}

// Zooming out past whole zoom levels keeps a symbol visible on every frame
// while the tiles of the higher zoom that leave are held for their fade.
@(test)
symbol_placement__symbols_stay_visible_while_zooming_out_across_tile_zooms :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_device(t, has_device()) do return
	map_ := display_make(still_options_default())
	defer display_destroy(&map_)
	still_map_load_json(
		&map_,
		`{
        "version": 8,
        "transition": {"duration": 0},
        "sources": {
            "point": {"type": "geojson", "data": {"type": "Point", "coordinates": [5.0, 5.0]}}
        },
        "layers": [
            {"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
            {
                "id": "symbols",
                "type": "symbol",
                "source": "point",
                "layout": {"icon-image": "marker", "icon-allow-overlap": true}
            }
        ]
    }`,
	)
	expect_ok(mln_engine.map_set_style_image(&map_.map_, marker()))
	still_map_jump(&map_, {center = ll(5.0, 5.0), zoom = 3.5})
	settle_placed(&map_)

	// Each zoom level once, so that the tiles of z3 to z6 are loaded and cached.
	for zoom in ([3]f64{4.5, 5.5, 6.5}) {
		still_map_jump(&map_, {zoom = zoom})
		settle_placed(&map_)
	}

	// Out past the zooms of the cached tiles slowly and fast, then back and
	// forth over one.
	zooms := make([dynamic]int, context.temp_allocator)
	for zoom := 64; zoom >= 35; zoom -= 1 {
		append(&zooms, zoom)
	}
	for zoom := 36; zoom <= 55; zoom += 2 {
		append(&zooms, zoom)
	}
	for zoom := 54; zoom >= 35; zoom -= 3 {
		append(&zooms, zoom)
	}
	append(&zooms, 48, 52, 48, 47, 46, 45, 44, 43, 42, 41, 40)
	for tenths, step in zooms {
		zoom := f64(tenths) / 10.0
		still_map_jump(&map_, {zoom = zoom})
		still_map_advance(&map_, 16 * time.Millisecond)
		display_frame_destroy(display_frame(&map_, .Force))
		image := still_map_image(&map_)
		defer mln_style.bitmap_image_destroy(&image)
		visible := false
		for i := 0; i + 4 <= len(image.data); i += 4 {
			visible ||= image.data[i] > 0
		}
		testing.expectf(t, visible, "symbol disappeared at step %d (zoom %.1f)", step, zoom)
	}
}
