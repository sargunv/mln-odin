#+test
#+private file
package mln_ffi_runtime_tests_integration

// A runtime map as the camera that `mln:engine`'s gesture recognizer moves
// without drawing: its reads come from the published snapshot, and its commands
// go out without waiting.

import "core:strings"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

at :: proc(x, y: f64) -> mln_engine.Screen_Coordinate {
	return {x, y}
}

@(test)
actor__gestures__the_recognizer_reads_and_moves_a_runtime_map :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	center, center_err := mln_style.lat_lng_make(10.0, 20.0)
	expect_ok(center_err)
	update := mln_engine.Camera_Update {
		camera = {center = center, zoom = 4.0},
	}
	wait(command(&map_, mln_runtime.map_update_camera, update))

	to_min, to_max := mln_engine.gesture_camera_zoom_headroom(&map_.gesture_camera)
	testing.expect(t, to_min <= 0.0 && to_max >= 0.0)
	under, zoom, found := mln_engine.gesture_camera_camera_for_box(
		&map_.gesture_camera,
		at(64.0, 64.0),
		at(192.0, 192.0),
	)
	testing.expect(t, found)
	testkit.expect_abs_diff_eq(t, zoom, 5.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, under.lat, 10.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, under.lon, 20.0, epsilon = 1e-6)

	// A drag to the right moves the map's content right: the center goes west.
	gestures := mln_engine.gesture_recognizer_make(mln_runtime.map_clone(&map_), mln_runtime.map_destroy)
	defer mln_engine.gesture_recognizer_destroy(&gestures)
	down := mln_engine.Input_Pointer_Down {
		id          = 1,
		kind        = .Mouse,
		position    = at(100.0, 128.0),
		drag_action = .Pan,
	}
	mln_engine.gesture_recognizer_handle(&gestures, down, 0.0)
	for step in 1 ..= 10 {
		position := at(100.0 + 10.0 * f64(step), 128.0)
		mln_engine.gesture_recognizer_handle(
			&gestures,
			mln_engine.Input_Pointer_Move{id = 1, position = position},
			16.0 * f64(step),
		)
	}
	// Held still past the release window, so no glide follows.
	mln_engine.gesture_recognizer_handle(
		&gestures,
		mln_engine.Input_Pointer_Up{id = 1, position = at(200.0, 128.0)},
		1000.0,
	)
	moved := wait(command(&map_, mln_runtime.map_camera)).camera
	testing.expectf(t, moved.center.lon < 20.0, "%v", moved.center)
	testkit.expect_abs_diff_eq(t, moved.zoom, 4.0, epsilon = 1e-9)

	wait(command(&map_, mln_runtime.map_release))
	wait(command(&runtime_.runtime, mln_runtime.runtime_release))
}

// A map of `map_`'s, in the identity projection, whose square spans lng
// -90 to 90 and lat -90 to 90, centered on `[lng, lat]` at `zoom`. Free it with
// `mln_runtime.map_destroy`.
identity_map :: proc(runtime_: ^mln_runtime.Runtime, lng_lat: [2]f64, zoom: f64) -> mln_runtime.Map {
	made := map_(runtime_)
	style := strings.builder_make(context.temp_allocator)
	strings.write_string(&style, `{"version":8,"projection":{"type":"identity"},"center":[`)
	support.write_rust_display_f64(&style, lng_lat[0])
	strings.write_string(&style, ",")
	support.write_rust_display_f64(&style, lng_lat[1])
	strings.write_string(&style, `],"zoom":`)
	support.write_rust_display_f64(&style, zoom)
	strings.write_string(&style, `,"sources":{},"layers":[]}`)
	wait(command(&made, mln_runtime.map_set_style_json, strings.to_string(style)))
	return made
}

// The recognizer reads a runtime map's points in the projection it draws
// in: at zoom 1 the identity's 180 degrees are 1024 pixels, so 64 pixels
// right of and above the center are 11.25 degrees east and north of it.
@(test)
actor__gestures__the_recognizer_reads_a_runtime_map_in_its_registered_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := identity_map(&runtime_, {45.0, 45.0}, 1.0)
	defer mln_runtime.map_destroy(&map_)

	under, _, found := mln_engine.gesture_camera_camera_for_box(&map_.gesture_camera, at(160.0, 32.0), at(224.0, 96.0))
	testing.expect(t, found)
	testkit.expect_abs_diff_eq(t, 56.25, under.lat, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 56.25, under.lon, epsilon = 1e-6)
	converter, converter_err := mln_runtime.map_view_converter(&map_, nil)
	expect_ok(converter_err)
	defer mln_engine.view_converter_destroy(&converter)
	location, location_err := mln_style.lat_lng_make(56.25, 56.25)
	expect_ok(location_err)
	projected := mln_engine.view_converter_pixel_for_lat_lng(&converter, &location).point
	testkit.expect_abs_diff_eq(t, 192.0, projected.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 64.0, projected.y, epsilon = 1e-6)
	to_min, to_max := mln_engine.gesture_camera_zoom_headroom(&map_.gesture_camera)
	testing.expect(t, to_min <= 0.0 && to_max >= 0.0)

	wait(command(&map_, mln_runtime.map_release))
}
