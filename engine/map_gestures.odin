package mln_engine

import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The `Gesture_Camera` implementation for `Map`, so
// `Gesture_Recognizer(Map)` drives the map directly.

@(private, rodata)
map_gesture_camera_vtable := Gesture_Camera_VTable {
	zoom_headroom      = map_zoom_headroom,
	camera_for_box     = map_camera_for_box,
	apply_camera_delta = map_gesture_camera_apply_camera_delta,
	update_camera      = map_gesture_camera_update_camera,
}

@(private = "file")
map_zoom_headroom :: proc(self: ^Gesture_Camera) -> (to_min, to_max: f64) {
	map_ := container_of(self, Map, "gesture_camera")
	return transform_state_zoom_headroom(&map_.transform.state)
}

@(private = "file")
map_camera_for_box :: proc(
	self: ^Gesture_Camera,
	a, b: Screen_Coordinate,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	map_ := container_of(self, Map, "gesture_camera")
	converter := map_view_converter(map_)
	defer view_converter_destroy(&converter)
	return view_converter_camera_for_box(&converter, a, b)
}

@(private = "file")
map_gesture_camera_apply_camera_delta :: proc(self: ^Gesture_Camera, delta: ^Camera_Delta) {
	map_ := container_of(self, Map, "gesture_camera")
	if _, err := map_apply_camera_delta(map_, delta); err != .None {
		b := strings.builder_make(context.temp_allocator)
		camera_error_format(&b, err)
		support.log_event(
			.Warn,
			LOG_TARGET_GENERAL,
			"A gesture's camera delta failed",
			{"error", strings.to_string(b)},
		)
	}
}

@(private = "file")
map_gesture_camera_update_camera :: proc(self: ^Gesture_Camera, update: ^Camera_Update) {
	map_ := container_of(self, Map, "gesture_camera")
	_ = map_update_camera(map_, update)
}
