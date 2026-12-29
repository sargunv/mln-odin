package mln_engine

import "core:math"
import mln_style "mln:style"
import "mln:support"

// Sky fog for flat maps and terrain.

// Frame-wide inputs to the fragment shader's `mln_fog` helper.
@(private)
Fog :: struct {
	// Linear, through a gamma of 2.2, and premultiplied.
	fog_color:     [4]f32,
	// Linear and premultiplied, as `fog_color`.
	horizon_color: [4]f32,
	// Camera distances to sea level and the far plane, in pixels.
	depth_range:   [2]f32,
	// Where in the depth the fog starts, from 0 to 1. At 1 there is no fog.
	ground_blend:  f32,
	// Where in the depth the fog starts to turn to the horizon's color,
	// from 0 to 1.
	horizon_blend: f32,
}

// No fog.
@(private)
FOG_NONE :: Fog {
	ground_blend  = 1.0,
	horizon_blend = 1.0,
}

// Whether a layer needs depth to apply the fog.
@(private)
fog_covers :: proc(self: ^Fog) -> bool {
	return self.ground_blend < 1.0 && self.depth_range[1] > self.depth_range[0]
}

// The fog visible in this view; none for a nil `sky`.
//
// The fog's depth runs from the camera's distance to sea level to the far
// plane. At low pitch the far plane sits just beyond the top of the
// viewport, so fade in from 60° to 70° to avoid fogging nearby ground.
// The globe's atmosphere takes over as the projection changes.
@(private)
fog_evaluate :: proc(sky: ^Evaluated_Sky, view: ^View) -> Fog {
	if sky == nil {
		return FOG_NONE
	}
	upright_pitch, _ := view_upright_pitch_and_roll(view)
	pitch := math.to_degrees(upright_pitch)
	opacity :=
		support.clamp_nan((pitch - 60.0) / 10.0, 0.0, 1.0) *
		support.clamp_nan(1.0 - camera_view_projection_transition(view), 0.0, 1.0)
	if opacity <= 0.0 {
		return FOG_NONE
	}
	opacity_ := f32(opacity)
	return {
		fog_color = linear(mln_style.evaluated_uniform(&sky.fog_color), opacity_),
		horizon_color = linear(mln_style.evaluated_uniform(&sky.horizon_color), opacity_),
		depth_range = {f32(view_camera_to_sea_level_distance(view)), f32(view_ground_far_z(view))},
		ground_blend = support.clamp_nan(mln_style.evaluated_uniform(&sky.fog_ground_blend), 0.0, 1.0),
		horizon_blend = support.clamp_nan(mln_style.evaluated_uniform(&sky.horizon_fog_blend), 0.0, 1.0),
	}
}

// `color` in linear sRGB components through a gamma of 2.2, premultiplied by
// its alpha times `opacity`.
@(private = "file")
linear :: proc(color: mln_style.Color, opacity: f32) -> [4]f32 {
	srgb := mln_style.color_to_srgb(color)
	alpha := srgb[3] * opacity
	if alpha <= 0.0 {
		return {}
	}
	return {math.pow(srgb[0], 2.2) * alpha, math.pow(srgb[1], 2.2) * alpha, math.pow(srgb[2], 2.2) * alpha, alpha}
}
