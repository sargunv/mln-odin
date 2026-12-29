package mln_engine

import "core:time"
import mln_style "mln:style"
import "mln:support"

// What a frame's update hands its encode.

// A frame, as its update leaves it for its encode: the camera, the values
// that the whole frame draws with, and the layers it draws. Free it with
// `render_frame_destroy`.
@(private)
Render_Frame :: struct {
	transform:               Transform_Parameters, // Owned.
	// Whether a gesture or an animation moves the camera.
	camera_moving:           bool,
	// The frame's time, from the host's clock; nil in still modes.
	time_point:              Maybe(time.Tick),
	light:                   Evaluated_Light, // Owned.
	sky:                     Maybe(Evaluated_Sky), // Owned.
	// Whether the frame draws terrain, which the layers that drape over it
	// don't draw onto, and under which the other 2D layers draw without
	// depth.
	terrain:                 bool,
	// What the frame clears to: the map's clear color, or the style's
	// bottom solid background layer when it replaces the clear.
	background_color:        mln_style.Color,
	// Lighting of a solid background folded into the clear color.
	background_lighting_mix: Maybe(f32),
	symbol_fade_change:      f32,
	// `Repaint_Now` while a transition or a fade still runs, which the next
	// frame continues, or when the map changes next on its own: a symbol
	// placement that isn't due yet.
	repaint:                 Repaint,
	// Whether every source, image and tile the frame needs had loaded.
	loaded:                  bool,
	placement_changed:       bool,
	// The indexes of the layers the frame draws, in the drawing order.
	layers:                  [dynamic]u32, // Owned.
	// When the frame's update started.
	started:                 time.Tick,
	// When the frame's update started placing symbols.
	symbols_started:         time.Tick,
	// The shapes the frame's placement tested, while a layer the frame draws
	// reads them; nil otherwise.
	collision_shapes:        ^Shared_Tested_Shapes, // Strong.
}

// A frame of `state` at `time_point` that draws no layers, started now.
// Returns memory from `allocator`; free it with `render_frame_destroy`.
@(private, require_results)
render_frame_make :: proc(
	state: ^View,
	camera_moving: bool,
	time_point: Maybe(time.Tick),
	allocator := context.allocator,
) -> Render_Frame {
	started := mln_style.clock_now(nil)
	return {
		transform = transform_parameters_make(state, allocator),
		camera_moving = camera_moving,
		time_point = time_point,
		layers = make([dynamic]u32, allocator),
		started = started,
		symbols_started = started,
	}
}

@(private)
render_frame_destroy :: proc(self: ^Render_Frame) {
	// The light and the sky are from the allocator of the frame's lists.
	allocator := self.layers.allocator if self.layers.allocator.procedure != nil else context.allocator
	transform_parameters_destroy(&self.transform)
	mln_style.light_properties_destroy(&self.light, allocator)
	if sky, ok := &self.sky.?; ok {
		mln_style.sky_properties_destroy(sky, allocator)
	}
	delete(self.layers)
	support.arc_release(self.collision_shapes)
	self^ = {}
}
