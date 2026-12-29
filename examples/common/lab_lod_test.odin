#+test
#+private file
package mln_examples_common

import "core:fmt"
import "core:testing"
import mln_engine "mln:engine"
import "mln:support/testkit"

// The control `id` of the level-of-detail popover, in temp memory.
lod_control :: proc(lab: ^Lab, id: string) -> (control: Control, ok: bool) {
	snapshot := lab_snapshot(lab, context.temp_allocator)
	for candidate in snapshot.lod {
		if candidate.id == id {
			return candidate, true
		}
	}
	return {}, false
}

slider :: proc(t: ^testing.T, lab: ^Lab, id: string, loc := #caller_location) -> f64 {
	control, ok := lod_control(lab, id)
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
preset :: proc(t: ^testing.T, lab: ^Lab, loc := #caller_location) -> string {
	control, ok := lod_control(lab, "preset")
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

set_lod_control :: proc(lab: ^Lab, id: string, value: Control_Value, map_: ^mln_engine.Map) {
	value := value
	effects := lab_set_lod_control(lab, id, &value, map_)
	lab_effects_destroy(&effects)
}

lab_tools :: proc(lab: ^Lab) -> Tool_State {
	snapshot := lab_snapshot(lab, context.temp_allocator)
	return snapshot.tools
}

@(test)
lab__lod__tests__the_controls_set_the_maps_tile_settings_and_the_tile_overlays :: proc(t: ^testing.T) {
	testkit.begin(t)
	context_options: mln_engine.Context_Options
	context_, context_err := mln_engine.context_with_registry(&context_options, registry())
	defer mln_engine.context_destroy(&context_)
	if context_err != nil {
		testing.fail_now(t, context_err.message)
	}
	options := mln_engine.MAP_OPTIONS_DEFAULT
	options.size = {256, 256}
	options.scale_factor = 1.0
	map_, map_err := mln_engine.context_create_map(&context_, options)
	defer mln_engine.map_destroy(&map_)
	if map_err != nil {
		testing.fail_now(t, map_err.message)
	}
	lab := lab_make()
	defer lab_destroy(&lab)

	// The sliders start at the settings a map starts with.
	tile := tile_settings(&map_)
	testing.expect_value(t, slider(t, &lab, "zoom-tolerance"), tile.lod_zoom_tolerance)
	testing.expect_value(t, slider(t, &lab, "zoom-shift"), tile.lod_zoom_shift)

	revision := lab.revision
	set_lod_control(&lab, "zoom-tolerance", 0.5, &map_)
	set_lod_control(&lab, "zoom-shift", -1.0, &map_)
	tile = tile_settings(&map_)
	testing.expect_value(t, [2]f64{tile.lod_zoom_tolerance, tile.lod_zoom_shift}, [2]f64{0.5, -1.0})
	testing.expect_value(
		t,
		[2]f64{slider(t, &lab, "zoom-tolerance"), slider(t, &lab, "zoom-shift")},
		[2]f64{0.5, -1.0},
	)
	testing.expect(t, lab.revision > revision)

	// A preset sets the tolerance, and the slider leaves the preset.
	testing.expect_value(t, preset(t, &lab), "")
	set_lod_control(&lab, "preset", "by-size", &map_)
	testing.expect_value(t, preset(t, &lab), "by-size")
	testing.expect_value(t, tile_settings(&map_).lod_zoom_tolerance, 0.0)
	set_lod_control(&lab, "preset", "one-zoom", &map_)
	testing.expect_value(t, preset(t, &lab), "one-zoom")
	testing.expect_value(t, tile_settings(&map_).lod_zoom_tolerance, 8.0)
	set_lod_control(&lab, "zoom-tolerance", 1.0, &map_)
	testing.expect_value(t, preset(t, &lab), "")
	set_lod_control(&lab, "zoom-tolerance", 2.5, &map_)
	testing.expect_value(t, preset(t, &lab), "default")

	// GL JS's preset follows the view: one zoom on a flat map up to a
	// pitch of 60 degrees, and each tile by its size past it.
	settings_err := mln_engine.map_set_camera_settings(&map_, &{max_pitch = mln_engine.Pitch_Limit(85.0)})
	if settings_err != nil {
		testing.fail_now(t, settings_err.message)
	}
	set_lod_control(&lab, "preset", "gl-js", &map_)
	testing.expect_value(t, preset(t, &lab), "gl-js")
	testing.expect_value(t, tile_settings(&map_).lod_zoom_tolerance, 8.0)
	mln_engine.map_jump_to(&map_, &{pitch = 70.0})
	lab_sync_lod(&lab, &map_)
	testing.expect_value(t, preset(t, &lab), "gl-js")
	testing.expect_value(t, slider(t, &lab, "zoom-tolerance"), 0.0)
	testing.expect_value(t, tile_settings(&map_).lod_zoom_tolerance, 0.0)
	mln_engine.map_jump_to(&map_, &{pitch = 30.0})
	lab_sync_lod(&lab, &map_)
	testing.expect_value(t, tile_settings(&map_).lod_zoom_tolerance, 8.0)

	// Each overlay has its own switch.
	set_lod_control(&lab, "tile-borders", true, &map_)
	tools := lab_tools(&lab)
	testing.expect(t, tools.tile_borders && !tools.tile_colors)
	set_lod_control(&lab, "tile-colors", true, &map_)
	set_lod_control(&lab, "tile-borders", false, &map_)
	tools = lab_tools(&lab)
	testing.expect(t, !tools.tile_borders && tools.tile_colors)
}
