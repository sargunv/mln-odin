package mln_engine

import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"

// Sky fog for ground and standing layers.

// Frame-wide inputs to the fragment shader's `mln_fog` helper.
@(private)
Fog :: struct {
	// Linear, through a gamma of 2.2, and premultiplied.
	fog_color:     [4]f32,
	// Linear and premultiplied, as `fog_color`.
	horizon_color: [4]f32,
	// Sky color in premultiplied sRGB, as in the sky pass.
	sky_color:     [4]f32,
	// The flat sky gradient over ground during a projection transition.
	sky_gradient:  [4]f32,
	// Camera distances at which fog depth is zero and one, in pixels.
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
// At low pitch the far plane sits just beyond the top of the viewport, so
// fade in from 60° to 70° to avoid fogging nearby ground.
@(private)
fog_evaluate :: proc(sky: ^Evaluated_Sky, view: ^View) -> Fog {
	if sky == nil {
		return FOG_NONE
	}
	upright_pitch, _ := view_upright_pitch_and_roll(view)
	pitch := math.to_degrees(upright_pitch)
	opacity := support.clamp_nan((pitch - 60.0) / 10.0, 0.0, 1.0)
	ground_blend := support.clamp_nan(mln_style.evaluated_uniform(&sky.fog_ground_blend), 0.0, 1.0)
	if opacity <= 0.0 || ground_blend >= 1.0 {
		return FOG_NONE
	}

	range := [2]f64{view_camera_to_sea_level_distance(view), view_ground_far_z(view)}
	sky_gradient: [4]f32
	globe := camera_view_projection_transition(view)
	if globe > 0.0 {
		camera := linalg.length(view_globe_camera_position(view))
		altitude := atmosphere_altitude_blend(camera - 1.0)
		atmosphere := support.max_num(
			support.clamp_nan(mln_style.evaluated_uniform(&sky.atmosphere_blend), 0.0, 1.0),
			mln_style.sky_properties_resolved_atmosphere_rim_blend(sky),
		)
		visible := (1.0 - altitude) * (1.0 - altitude * f64(atmosphere))

		// The ray to the limb is tangent to the surface. When the center
		// lies beyond it, no visible ground is farther than the center.
		surface :=
			1.0 +
			support.min_num(view_center_altitude(view), 0.0) / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
		horizon := math.sqrt(support.max_num((camera - surface) * (camera + surface), 0.0)) * view_globe_radius(view)
		center := view_camera_to_center_distance(view)
		if horizon > center {
			opacity *= (1.0 - globe) + globe * visible
			if globe < 1.0 {
				// Curved ground can extend into the flat sky. Continue
				// its gradient past the flat far plane, fading its slope
				// as the flat horizon gives way to the globe's limb.
				band := f64(mln_style.evaluated_uniform(&sky.sky_horizon_blend)) * f64(view_size(view).height) * 0.5
				scale := (1.0 - globe) / support.max_num(band, 1e-6)
				normal := view_up_the_map(view) * scale
				sky_gradient = {
					f32(normal.x),
					-f32(normal.y),
					f32(view_sky_horizon(view) * scale),
					f32(1.0 / range[1]),
				}
			}
			range = blend_depth_ranges(range, {center, horizon}, globe)
		} else {
			opacity *= 1.0 - globe
		}
	}
	if opacity <= 0.0 {
		return FOG_NONE
	}
	opacity_ := f32(opacity)
	return {
		fog_color = linear(mln_style.evaluated_uniform(&sky.fog_color), opacity_),
		horizon_color = linear(mln_style.evaluated_uniform(&sky.horizon_color), opacity_),
		sky_color = mln_style.color_to_premultiplied(mln_style.evaluated_uniform(&sky.sky_color)) * opacity_,
		sky_gradient = sky_gradient,
		depth_range = ([2]f32)(range),
		ground_blend = ground_blend,
		horizon_blend = support.clamp_nan(mln_style.evaluated_uniform(&sky.horizon_fog_blend), 0.0, 1.0),
	}
}

// Perspective depth is a - b / w. Blend the coefficients once per frame and
// recover the distances where the blended depth is zero and one.
@(private = "file")
blend_depth_ranges :: proc(flat, curved: [2]f64, t: f64) -> [2]f64 {
	if t >= 1.0 || flat[1] <= flat[0] {
		return curved
	}
	a := (1.0 - t) * flat[1] / (flat[1] - flat[0])
	b := t * curved[1] / (curved[1] - curved[0])
	slope := a * flat[0] + b * curved[0]
	return {slope / (a + b), slope / (a + b - 1.0)}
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
