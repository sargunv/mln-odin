package mln_engine

import mln_style "mln:style"

// The camera the recognizer moves: `mln_runtime`'s `Map`, and in this package's
// tests a bare transform.

// Camera queries and commands used by the recognizer. A runtime may queue
// commands, so a query sees the latest published state.
//
// An implementation embeds this interface as a field named `gesture_camera`,
// which its constructor points at its vtable, and finds itself with
// `container_of`. `Gesture_Recognizer` reaches its camera through that field.
Gesture_Camera :: struct {
	vtable: ^Gesture_Camera_VTable,
}

// Every slot is required.
Gesture_Camera_VTable :: struct {
	zoom_headroom:      proc(self: ^Gesture_Camera) -> (to_min, to_max: f64),
	camera_for_box:     proc(
		self: ^Gesture_Camera,
		a, b: Screen_Coordinate,
	) -> (
		center: mln_style.Lat_Lng,
		zoom: f64,
		ok: bool,
	),
	apply_camera_delta: proc(self: ^Gesture_Camera, delta: ^Camera_Delta),
	update_camera:      proc(self: ^Gesture_Camera, update: ^Camera_Update),
}

// Minimum and maximum zoom relative to the current zoom.
gesture_camera_zoom_headroom :: proc(self: ^Gesture_Camera) -> (to_min, to_max: f64) {
	return self.vtable.zoom_headroom(self)
}

// The `(center, zoom)` that fits the screen box from `a` to `b` (logical
// pixels, y down) in the viewport; `ok` is false when the box is degenerate or
// covers no visible ground (such as a box drawn in the sky).
gesture_camera_camera_for_box :: proc(
	self: ^Gesture_Camera,
	a, b: Screen_Coordinate,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	return self.vtable.camera_for_box(self, a, b)
}

// Applies a delta as `map_apply_camera_delta` does. The recognizer only sends
// valid deltas.
gesture_camera_apply_camera_delta :: proc(self: ^Gesture_Camera, delta: ^Camera_Delta) {
	self.vtable.apply_camera_delta(self, delta)
}

gesture_camera_update_camera :: proc(self: ^Gesture_Camera, update: ^Camera_Update) {
	self.vtable.update_camera(self, update)
}
