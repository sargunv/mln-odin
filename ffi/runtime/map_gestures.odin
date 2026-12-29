package mln_ffi_runtime

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

// A map as the camera that `mln_engine`'s gesture recognizer moves: it reads
// the map's published snapshot and ground, and sends camera commands, without
// waiting for them.

// What `Map.gesture_camera` calls.
@(private, rodata)
map_gesture_camera_vtable := mln_engine.Gesture_Camera_VTable {
	zoom_headroom      = map_zoom_headroom,
	camera_for_box     = map_camera_for_box,
	apply_camera_delta = map_gesture_camera_apply_camera_delta,
	update_camera      = map_gesture_camera_update_camera,
}

// Logs a command that a released map refused, which the recognizer can't act
// on.
@(private = "file")
sent :: proc {
	sent_value,
	sent_plain,
}

@(private = "file")
sent_plain :: proc(err: mln_style.Error) {
	if err != nil {
		support.log_event(.Warn, LOG_TARGET_GENERAL, "A gesture's camera command failed", {"error", err.message})
	}
}

@(private = "file")
sent_value :: proc(_: $T, err: mln_style.Error) {
	sent_plain(err)
}

@(private = "file")
map_zoom_headroom :: proc(self: ^mln_engine.Gesture_Camera) -> (to_min, to_max: f64) {
	map_ := container_of(self, Map, "gesture_camera")
	state, err := map_lock_published(map_)
	if err != nil {
		return 0, 0
	}
	defer map_unlock_published(map_)
	return state.zoom_headroom[0], state.zoom_headroom[1]
}

@(private = "file")
map_camera_for_box :: proc(
	self: ^mln_engine.Gesture_Camera,
	a, b: mln_engine.Screen_Coordinate,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	map_ := container_of(self, Map, "gesture_camera")
	converter, err := map_view_converter(map_, nil)
	if err != nil {
		return {}, 0, false
	}
	defer mln_engine.view_converter_destroy(&converter)
	return mln_engine.view_converter_camera_for_box(&converter, a, b)
}

@(private = "file")
map_gesture_camera_apply_camera_delta :: proc(self: ^mln_engine.Gesture_Camera, delta: ^mln_engine.Camera_Delta) {
	map_ := container_of(self, Map, "gesture_camera")
	sent(map_apply_camera_delta(map_, delta^, reply_ignore(Applied)))
}

@(private = "file")
map_gesture_camera_update_camera :: proc(self: ^mln_engine.Gesture_Camera, update: ^mln_engine.Camera_Update) {
	map_ := container_of(self, Map, "gesture_camera")
	sent(map_update_camera(map_, update^, reply_ignore(Applied)))
}
