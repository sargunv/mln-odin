#+test
#+private file
package mln_examples_common

import "core:fmt"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

// The control `id` of the level-of-detail popover, in temp memory.
lod_control :: proc(app: ^App, id: string) -> (control: Control, ok: bool) {
	snapshot := app_snapshot(app, context.temp_allocator)
	for candidate in snapshot.lod {
		if candidate.id == id {
			return candidate, true
		}
	}
	return {}, false
}

slider :: proc(t: ^testing.T, app: ^App, id: string, loc := #caller_location) -> f64 {
	control, ok := lod_control(app, id)
	if !ok {
		testing.fail_now(t, fmt.tprintf("no control %s", id), loc = loc)
	}
	kind, is_slider := control.kind.(Control_Kind_Slider)
	if !is_slider {
		testing.fail_now(t, fmt.tprintf("%s is %v", id, control.kind), loc = loc)
	}
	return kind.value
}

// The preset the control shows, in temp memory.
preset :: proc(t: ^testing.T, app: ^App, loc := #caller_location) -> string {
	control, ok := lod_control(app, "preset")
	if !ok {
		testing.fail_now(t, "no preset control", loc = loc)
	}
	kind, is_segmented := control.kind.(Control_Kind_Segmented)
	if !is_segmented {
		testing.fail_now(t, fmt.tprintf("the preset is %v", control.kind), loc = loc)
	}
	return kind.value
}

tile_settings :: proc(map_: ^mln_engine.Map) -> mln_engine.Tile_Settings {
	snapshot := mln_engine.map_snapshot(map_)
	defer mln_engine.map_snapshot_destroy(&snapshot)
	return snapshot.tile
}

set_lod_control :: proc(app: ^App, id: string, value: Control_Value, map_: ^mln_engine.Map) {
	drop_requests(app_edit(app, {panel = Panel_Lod{}, id = id, value = value}, map_))
}

app_tools :: proc(app: ^App) -> Tool_State {
	snapshot := app_snapshot(app, context.temp_allocator)
	return snapshot.tools
}

lod_state_of :: proc(t: ^testing.T, json_: string, loc := #caller_location) -> Lod_State {
	lod, err := serde_json.read_document(json_, lod_state_from_json, context.temp_allocator)
	testing.expect(t, err == nil, json_, loc = loc)
	return lod
}

@(test)
app__lod__tests__restoring_a_view_applies_presets_and_custom_tolerances_to_the_map_and_panel :: proc(t: ^testing.T) {
	testkit.begin(t)
	fixture: App_Fixture
	app_fixture_init(t, &fixture)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_
	tools := Tool_State {
		tile_borders = true,
		inspect      = true,
	}
	lod := lod_state_of(t, `{"preset":"one-zoom","zoomTolerance":2.5,"zoomShift":1.5}`)
	app_restore_view(app, tools, lod, map_)
	testing.expect_value(t, app_tools(app), tools)
	testing.expect_value(t, tile_settings(map_).lod_zoom_tolerance, 8.0)
	testing.expect_value(t, tile_settings(map_).lod_zoom_shift, 1.5)
	lod = lod_state_of(t, `{"preset":null,"zoomTolerance":1.5,"zoomShift":0}`)
	app_restore_view(app, tools, lod, map_)
	testing.expect_value(t, app_snapshot(app, context.temp_allocator).lod_settings, lod)
	testing.expect_value(t, tile_settings(map_).lod_zoom_tolerance, 1.5)
	testing.expect_value(t, tile_settings(map_).lod_zoom_shift, 0.0)
}

@(test)
app__lod__tests__the_controls_set_the_maps_tile_settings_and_the_tile_overlays :: proc(t: ^testing.T) {
	testkit.begin(t)
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {256, 256}
	options.scale_factor = 1.0
	fixture: App_Fixture
	app_fixture_init(t, &fixture, options)
	defer app_fixture_destroy(&fixture)
	app, map_ := &fixture.app, &fixture.map_

	// The sliders start at the settings a map starts with.
	tile := tile_settings(map_)
	testing.expect_value(t, slider(t, app, "zoom-tolerance"), tile.lod_zoom_tolerance)
	testing.expect_value(t, slider(t, app, "zoom-shift"), tile.lod_zoom_shift)

	revision := app.revision
	set_lod_control(app, "zoom-tolerance", 0.5, map_)
	set_lod_control(app, "zoom-shift", -1.0, map_)
	tile = tile_settings(map_)
	testing.expect_value(t, [2]f64{tile.lod_zoom_tolerance, tile.lod_zoom_shift}, [2]f64{0.5, -1.0})
	testing.expect_value(t, [2]f64{slider(t, app, "zoom-tolerance"), slider(t, app, "zoom-shift")}, [2]f64{0.5, -1.0})
	testing.expect(t, app.revision > revision)

	// A preset sets the tolerance, and the slider leaves the preset.
	testing.expect_value(t, preset(t, app), "")
	set_lod_control(app, "preset", "by-size", map_)
	testing.expect_value(t, preset(t, app), "by-size")
	testing.expect_value(t, tile_settings(map_).lod_zoom_tolerance, 0.0)
	set_lod_control(app, "preset", "one-zoom", map_)
	testing.expect_value(t, preset(t, app), "one-zoom")
	testing.expect_value(t, tile_settings(map_).lod_zoom_tolerance, 8.0)
	set_lod_control(app, "zoom-tolerance", 1.0, map_)
	testing.expect_value(t, preset(t, app), "")
	set_lod_control(app, "zoom-tolerance", 2.5, map_)
	testing.expect_value(t, preset(t, app), "default")

	// GL JS's preset follows the view: one zoom on a flat map up to a
	// pitch of 60 degrees, and each tile by its size past it.
	settings_err := mln_engine.map_set_camera_settings(map_, &{max_pitch = mln_engine.Pitch_Limit(85.0)})
	if settings_err != nil {
		testing.fail_now(t, settings_err.message)
	}
	set_lod_control(app, "preset", "gl-js", map_)
	testing.expect_value(t, preset(t, app), "gl-js")
	testing.expect_value(t, tile_settings(map_).lod_zoom_tolerance, 8.0)
	mln_engine.map_jump_to(map_, &{pitch = 70.0})
	app_sync_lod(app, map_)
	testing.expect_value(t, preset(t, app), "gl-js")
	testing.expect_value(t, slider(t, app, "zoom-tolerance"), 0.0)
	testing.expect_value(t, tile_settings(map_).lod_zoom_tolerance, 0.0)
	mln_engine.map_jump_to(map_, &{pitch = 30.0})
	app_sync_lod(app, map_)
	testing.expect_value(t, tile_settings(map_).lod_zoom_tolerance, 8.0)

	// Each overlay has its own switch.
	set_lod_control(app, "tile-borders", true, map_)
	tools := app_tools(app)
	testing.expect(t, tools.tile_borders && !tools.tile_colors)
	set_lod_control(app, "tile-colors", true, map_)
	set_lod_control(app, "tile-borders", false, map_)
	tools = app_tools(app)
	testing.expect(t, !tools.tile_borders && tools.tile_colors)
}
