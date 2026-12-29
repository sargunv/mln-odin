#+test
#+private file
package mln_ffi_runtime_tests_integration

// A runtime map over terrain as the camera that `mln:engine`'s gesture
// recognizer moves, reading the ground published beside its snapshot after a
// rendered still image.

import "core:c/libc"
import "core:math"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

at :: proc(x, y: f64) -> mln_engine.Screen_Coordinate {
	return {x, y}
}

// Whether `a` and `b` are within `tolerance` degrees of each other, on each
// axis.
near :: proc(a, b: mln_style.Lat_Lng, tolerance: f64) -> bool {
	return abs(a.lat - b.lat) <= tolerance && abs(a.lon - b.lon) <= tolerance
}

at_height :: proc(view: ^mln_engine.View, point: mln_engine.Screen_Coordinate, height: f64) -> mln_style.Lat_Lng {
	point := point
	lat_lng, err := mln_engine.view_screen_coordinate_to_lat_lng_at(view, &point, height, .Unwrapped)
	expect_ok(err)
	return lat_lng
}

bounds_mid :: proc(points: [4]mln_style.Lat_Lng) -> mln_style.Lat_Lng {
	min_lat, max_lat := math.INF_F64, math.NEG_INF_F64
	min_lon, max_lon := math.INF_F64, math.NEG_INF_F64
	for point in points {
		min_lat = support.min_num(min_lat, point.lat)
		max_lat = support.max_num(max_lat, point.lat)
		min_lon = support.min_num(min_lon, point.lon)
		max_lon = support.max_num(max_lon, point.lon)
	}
	mid, err := mln_style.lat_lng_make(support.midpoint(min_lat, max_lat), support.midpoint(min_lon, max_lon))
	expect_ok(err)
	return mid
}

// A box zoom over terrain centers on the ground under the box's middle,
// which the map publishes beside its snapshot for the recognizer's reads:
// here ground 1000 m high under a center that the terrain doesn't clamp,
// at sea level. The map's projection converts on that ground too.
@(test)
gestures__a_box_zoom_over_terrain_centers_on_the_boxed_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	serve_level_dem(&runtime_)
	map_ := level_terrain_map(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	// The still draws the terrain, and the map publishes its ground.
	wait(command(&map_, mln_runtime.map_request_still_image))
	shown := snapshot(&map_)
	defer mln_engine.map_snapshot_destroy(&shown)
	testing.expect_value(t, shown.view.camera.center_altitude, 0.0)

	// The box from (78, 150) to (178, 250) lies in the foreground on the
	// 1000 m terrain plateau. Because the map is pitched 60°, the ground
	// footprint is centered on the midpoint of the 1000 m ground bounds
	// (distinct from sea level) and zooms deeper than flat 2D screen ratios.
	middle := at(128.0, 200.0)
	state, state_err := mln_engine.map_view_to_state(&shown.view)
	expect_ok(state_err)
	defer mln_engine.transform_state_destroy(&state)
	view := &state.view
	ground := at_height(view, middle, 1000.0)
	sea_level := at_height(view, middle, 0.0)
	testing.expectf(t, !near(ground, sea_level, 1e-3), "%v %v", ground, sea_level)
	converter, converter_err := mln_runtime.map_view_converter(&map_, nil)
	expect_ok(converter_err)
	defer mln_engine.view_converter_destroy(&converter)
	under, under_err := mln_engine.view_converter_lat_lng_for_pixel(&converter, &middle, .Unwrapped)
	expect_ok(under_err)
	testing.expectf(t, near(under, ground, 1e-6), "%v, not %v", under, ground)

	corners := [4]mln_engine.Screen_Coordinate{at(78.0, 150.0), at(178.0, 150.0), at(178.0, 250.0), at(78.0, 250.0)}
	ground_corners, sea_corners: [4]mln_style.Lat_Lng
	for corner, i in corners {
		ground_corners[i] = at_height(view, corner, 1000.0)
		sea_corners[i] = at_height(view, corner, 0.0)
	}
	ground_mid := bounds_mid(ground_corners)
	sea_mid := bounds_mid(sea_corners)
	testing.expectf(t, !near(ground_mid, sea_mid, 1e-3), "%v %v", ground_mid, sea_mid)

	gestures := mln_engine.gesture_recognizer_make(mln_runtime.map_clone(&map_), mln_runtime.map_destroy)
	defer mln_engine.gesture_recognizer_destroy(&gestures)
	mln_engine.gesture_recognizer_handle(
		&gestures,
		mln_engine.Input_Pointer_Down{id = 1, kind = .Mouse, position = at(78.0, 150.0), drag_action = .Box_Zoom},
		0.0,
	)
	mln_engine.gesture_recognizer_handle(
		&gestures,
		mln_engine.Input_Pointer_Move{id = 1, position = at(178.0, 250.0)},
		16.0,
	)
	mln_engine.gesture_recognizer_handle(
		&gestures,
		mln_engine.Input_Pointer_Up{id = 1, position = at(178.0, 250.0)},
		32.0,
	)
	// A still map's ease ends with the next still.
	wait(command(&map_, mln_runtime.map_request_still_image))
	boxed := wait(command(&map_, mln_runtime.map_camera)).camera
	testing.expectf(t, near(boxed.center, ground_mid, 1e-4), "%v, not %v", boxed.center, ground_mid)
	testing.expectf(t, !near(boxed.center, sea_mid, 1e-3), "%v fell back to sea level", boxed.center)
	// The foreground terrain box covers less ground per pixel than the map
	// center, so perspective-aware box zoom zooms deeper than flat `log2(2.56)`.
	testing.expectf(t, boxed.zoom > 12.0 + libc.log2(2.56), "zoom=%v", boxed.zoom)

	wait(command(&map_, mln_runtime.map_release))
}
