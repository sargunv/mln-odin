package mln_engine

import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"

// Ground/sphere anchor planes and near-horizon pan/zoom/pivot conditioning.

@(private = "file")
NEAR_CENTER :: f64(1e-2)
@(private = "file")
MAX_ANCHOR_RISE :: f64(0.9)
@(private = "file")
MAX_PAN_VERTICAL_GAIN :: f64(3.0)
@(private = "file")
MAX_PAN_HORIZONTAL_GAIN :: f64(2.0)

@(private)
ZOOM_ANCHOR_EXACT_REACH :: f64(1.0)
@(private)
ZOOM_ANCHOR_MAX_REACH :: f64(1.5)
@(private)
ZOOM_SKY_FADE_HEIGHT :: f64(0.2)
@(private)
PIVOT_BEARING_EXACT_REACH :: f64(1.2)
@(private)
PIVOT_BEARING_CENTERED_REACH :: f64(2.4)
@(private)
PIVOT_PITCH_EXACT_SENSITIVITY :: f64(3.0)
@(private)
PIVOT_PITCH_CENTERED_SENSITIVITY :: f64(8.0)

@(private)
anchor_reach_unit :: proc(view: ^View) -> f64 {
	size := view_size(view)
	d := 0.5 * f64(size.height) / support.tan(view_perspective_fov(view) / 2.0)
	return support.max_num(d, 0.5 * support.hypot(f64(size.width), f64(size.height)))
}

// C^1 hyperbolic saturation: identity up to `exact`, approaching `max_` smoothly.
@(private)
saturate_reach :: proc(value, exact, max_: f64) -> f64 {
	if value <= exact {
		return value
	}
	room, excess := max_ - exact, value - exact
	return exact + room * excess / (room + excess)
}

@(private)
smoothstep :: proc(edge0, edge1, x: f64) -> f64 {
	t := support.clamp_nan((x - edge0) / (edge1 - edge0), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)
}

// Unrolled camera screen frame about the focal point (`u` right, `v` up toward horizon).
@(private)
Flat_Camera_Frame :: struct {
	center:  Screen_Coordinate,
	d:       f64,
	sin_psi: f64,
	cos_psi: f64,
	sin_p:   f64,
	cos_p:   f64,
}

@(private)
flat_camera_frame_from_view :: proc(view: ^View) -> Flat_Camera_Frame {
	size := view_size(view)
	center := view_focal_point(view)
	d := 0.5 * f64(size.height) / support.tan(view_perspective_fov(view) / 2.0)
	pitch, roll := view_upright_pitch_and_roll(view)
	sin_psi, cos_psi := support.sin_cos(roll - view_north_orientation_angle(view))
	sin_p, cos_p := support.sin_cos(pitch)
	return {center = center, d = d, sin_psi = sin_psi, cos_psi = cos_psi, sin_p = sin_p, cos_p = cos_p}
}

@(private)
flat_camera_frame_to_unrolled :: proc(self: ^Flat_Camera_Frame, p: ^Screen_Coordinate) -> (u, v: f64) {
	sx, sy := p.x - self.center.x, self.center.y - p.y
	return sx * self.cos_psi + sy * self.sin_psi, -sx * self.sin_psi + sy * self.cos_psi
}

@(private)
flat_camera_frame_to_screen :: proc(self: ^Flat_Camera_Frame, u, v: f64) -> Screen_Coordinate {
	return {self.center.x + u * self.cos_psi - v * self.sin_psi, self.center.y - (u * self.sin_psi + v * self.cos_psi)}
}

@(private = "file")
flat_camera_frame_q :: proc(self: ^Flat_Camera_Frame, v: f64) -> f64 {
	return self.cos_p - (v / self.d) * self.sin_p
}

@(private = "file")
can_condition_flat :: proc(view: ^View, p: ^Screen_Coordinate) -> bool {
	return(
		support.is_finite(p^) &&
		!mln_style.size_is_empty(view_size(view)) &&
		!camera_projection_is_oblique(view_params(view).camera_projection) &&
		!view_is_globe(view) \
	)
}

@(private)
transform_clamp_anchor_height :: proc(self: ^Transform, height: f64) -> f64 {
	view := &self.state.view
	alt := view_center_altitude(view)
	return support.min_num(height, alt + MAX_ANCHOR_RISE * (view_eye_position(view).z - alt))
}

@(private)
transform_anchor_plane :: proc(self: ^Transform, grabbed, anchor: ^Screen_Coordinate) -> (meters: f64, ok: bool) {
	view := &self.state.view
	grabbed_height := transform_grabbed_height(self, grabbed) or_return
	height := transform_clamp_anchor_height(self, grabbed_height)
	center := view_focal_point(view)
	pivot :=
		grabbed^ == anchor^ &&
		support.powi(anchor.x - center.x, 2) + support.powi(anchor.y - center.y, 2) < NEAR_CENTER
	if !pivot && sees_plane(view, anchor, height) && sees_plane(view, grabbed, height) {
		return height, true
	}
	return 0, false
}

@(private)
transform_grabbed_height :: proc(self: ^Transform, grabbed: ^Screen_Coordinate) -> (meters: f64, ok: bool) {
	terrain, has_terrain := &self.terrain.?
	if !has_terrain {
		return 0.0, true
	}
	if terrain.elevation == nil {
		return 0, false
	}
	hit := view_ground_at_pixel(&self.state.view, grabbed, terrain.elevation) or_return
	return hit.height, true
}

@(private)
transform_anchor_height :: proc(self: ^Transform, grabbed, anchor: ^Screen_Coordinate) -> f64 {
	return transform_anchor_plane(self, grabbed, anchor) or_else view_center_altitude(&self.state.view)
}

// The error lives in temp memory.
@(private)
transform_center_moving_on_plane :: proc(
	self: ^Transform,
	from, to: ^Screen_Coordinate,
	height: f64,
) -> (
	center: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	location := transform_screen_coordinate_to_lat_lng_at(self, from, height, .Unwrapped) or_return
	return transform_state_center_for_lat_lng_at(&self.state, &location, to, height)
}

// Flat-map pan on plane `height` with smooth gain saturation near/above the
// horizon. The error lives in temp memory.
@(private)
transform_center_panning_on_plane :: proc(
	self: ^Transform,
	from, to: ^Screen_Coordinate,
	height: f64,
) -> (
	center: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	// The ground's distance along the view and across it at `v`, whose ray
	// descends at `qv`, linear below the least `q` that each gain allows.
	Curve :: struct {
		h0, d, sin_p, q_y_min, q_x_min, v_y0: f64,
	}
	y_at :: proc(c_: ^Curve, v, qv: f64) -> f64 {
		if qv >= c_.q_y_min {
			return c_.h0 * c_.d / (c_.sin_p * qv)
		}
		return c_.h0 * c_.d / (c_.sin_p * c_.q_y_min) + MAX_PAN_VERTICAL_GAIN * (v - c_.v_y0)
	}
	gx :: proc(c_: ^Curve, qv: f64) -> f64 {
		return c_.h0 / support.max_num(qv, c_.q_x_min)
	}
	conv_at :: proc(c_: ^Curve, qv: f64) -> f64 {
		if qv >= c_.q_y_min {
			return c_.h0 / qv
		} else if qv > 0.0 {
			return c_.h0 / c_.q_y_min + 0.5 * MAX_PAN_VERTICAL_GAIN * (c_.q_y_min * c_.q_y_min - qv * qv) / c_.q_y_min
		}
		return 1.5 * c_.h0 / c_.q_y_min
	}

	view := &self.state.view
	if !can_condition_flat(view, from) || !support.is_finite(to^) {
		return transform_center_moving_on_plane(self, from, to, height)
	}
	frame := flat_camera_frame_from_view(view)
	d := frame.d
	h0 := (view_eye_position(view).z - height) / view_meters_per_pixel(view) / d
	u1, v1 := flat_camera_frame_to_unrolled(&frame, from)
	u2, v2 := flat_camera_frame_to_unrolled(&frame, to)
	sin_p, cos_p := frame.sin_p, frame.cos_p

	dx_ground, dy_ground: f64
	if !support.is_finite(h0) || h0 <= 0.0 {
		dx_ground, dy_ground = u2 - u1, (v2 - v1) * MAX_PAN_VERTICAL_GAIN
	} else if abs(sin_p) < 1e-9 {
		if sees_plane(view, from, height) && sees_plane(view, to, height) {
			return transform_center_moving_on_plane(self, from, to, height)
		}
		s := h0 / cos_p
		dx_ground, dy_ground = (u2 - u1) * s, (v2 - v1) * s
	} else {
		q1, q2 := flat_camera_frame_q(&frame, v1), flat_camera_frame_q(&frame, v2)
		q_y_min := math.sqrt(h0 / MAX_PAN_VERTICAL_GAIN)
		q_x_min := h0 / MAX_PAN_HORIZONTAL_GAIN
		q_exact := support.max_num(q_y_min, q_x_min)
		if q1 >= q_exact && q2 >= q_exact && sees_plane(view, from, height) && sees_plane(view, to, height) {
			return transform_center_moving_on_plane(self, from, to, height)
		}
		curve := Curve {
			h0      = h0,
			d       = d,
			sin_p   = sin_p,
			q_y_min = q_y_min,
			q_x_min = q_x_min,
			v_y0    = d * (cos_p - q_y_min) / sin_p,
		}
		dx_ground =
			support.midpoint(gx(&curve, q1), gx(&curve, q2)) * (u2 - u1) +
			support.midpoint(u1, u2) * (conv_at(&curve, q2) - conv_at(&curve, q1))
		dy_ground = y_at(&curve, v2, q2) - y_at(&curve, v1, q1)
	}

	sin_b, cos_b := support.sin_cos(view_upright_bearing_rad(view))
	scale, world := view_scale(view), view_world(view)
	at := view_center(view, .Unwrapped)
	cc := mln_style.world_mapping_project(world, &at, scale)
	point := [2]f64{cc.x - dx_ground * cos_b - dy_ground * sin_b, cc.y - dx_ground * sin_b + dy_ground * cos_b}
	return mln_style.world_mapping_unproject(world, &point, scale, .Unwrapped)
}

// The point to zoom around for `anchor`, and the height of its plane.
@(private)
transform_conditioned_zoom_anchor :: proc(
	self: ^Transform,
	anchor: ^Screen_Coordinate,
	height: f64,
) -> (
	point: Screen_Coordinate,
	plane_height: f64,
	ok: bool,
) {
	view := &self.state.view
	if !can_condition_flat(view, anchor) {
		return anchor^, height, true
	}
	frame := flat_camera_frame_from_view(view)
	if abs(frame.sin_p) < 1e-9 {
		return anchor^, height, true
	}
	u, v := flat_camera_frame_to_unrolled(&frame, anchor)
	q := flat_camera_frame_q(&frame, v)
	unit := anchor_reach_unit(view)
	wx, wy := frame.cos_p * u, v
	w_len := support.hypot(wx, wy)
	max_v := frame.d * support.tan(max_mercator_horizon_angle() - abs(view_pitch(view))) * 0.95
	r_exact, r_max: f64
	if v > 0.0 {
		if max_v <= 0.0 {
			return {}, 0, false
		}
		q_far := flat_camera_frame_q(&frame, max_v)
		r_far := max_v / q_far if q_far > 1e-9 else math.INF_F64
		dir_y, dir_len: f64
		if q > 0.0 {
			dir_y, dir_len = wy, w_len
		} else {
			dir_y, dir_len = frame.d / frame.sin_p, support.hypot(u, frame.d / frame.sin_p)
		}
		r_far_ray := r_far * (dir_len / dir_y) if dir_y > 1e-12 else math.INF_F64
		r_max = support.min_num(ZOOM_ANCHOR_MAX_REACH * unit, r_far_ray)
		r_exact = support.min_num(ZOOM_ANCHOR_EXACT_REACH * unit, 0.8 * r_max)
	} else {
		r_exact, r_max = ZOOM_ANCHOR_EXACT_REACH * unit, ZOOM_ANCHOR_MAX_REACH * unit
	}

	if q > 0.0 && w_len <= r_exact * q && sees_plane(view, anchor, height) {
		return anchor^, height, true
	}
	if q > 0.0 {
		near, far, sighted := view_line_of_sight(view, anchor)
		if sighted &&
		   far.z < near.z &&
		   far.z <= height &&
		   height < near.z &&
		   !view_has_lat_lng_at(view, anchor, height) {
			return {}, 0, false
		}
	}

	tx, ty: f64
	if q > 0.0 {
		if w_len <= r_exact * q {
			tx, ty = wx / q, wy / q
		} else if w_len <= 1e-12 {
			return {}, 0, false
		} else {
			room, excess_q := r_max - r_exact, w_len - r_exact * q
			r_tilde := r_exact + room * excess_q / (room * q + excess_q) if room > 0.0 else r_max
			tx, ty = r_tilde * wx / w_len, r_tilde * wy / w_len
		}
	} else {
		sky_fade := smoothstep(
			ZOOM_SKY_FADE_HEIGHT * f64(view_size(view).height),
			0.0,
			v - frame.d * frame.cos_p / frame.sin_p,
		)
		hx, hy := u, frame.d / frame.sin_p
		h_len := support.hypot(hx, hy)
		if sky_fade <= 0.0 || h_len <= 1e-12 {
			return {}, 0, false
		}
		r_tilde := r_max * sky_fade
		tx, ty = r_tilde * hx / h_len, r_tilde * hy / h_len
	}

	denom := ty * frame.sin_p + frame.d
	if denom <= 1e-9 || !support.is_finite(denom) {
		return {}, 0, false
	}
	out := flat_camera_frame_to_screen(&frame, tx * frame.d / denom, frame.d * ty * frame.cos_p / denom)
	alt := view_center_altitude(view)
	if !sees_plane(view, &out, alt) {
		return {}, 0, false
	}
	return out, alt, true
}

@(private)
transform_conditioned_flat_pivot_anchor :: proc(
	self: ^Transform,
	anchor: ^Screen_Coordinate,
	height: f64,
	changes_bearing: bool,
	changes_pitch: bool,
) -> (
	point: Screen_Coordinate,
	ok: bool,
) {
	view := &self.state.view
	if !can_condition_flat(view, anchor) {
		return anchor^, true
	}
	frame := flat_camera_frame_from_view(view)
	if abs(frame.sin_p) < 1e-9 {
		return anchor^, true
	}
	if !sees_plane(view, anchor, height) {
		return {}, false
	}
	u, v := flat_camera_frame_to_unrolled(&frame, anchor)
	q := flat_camera_frame_q(&frame, v)
	h0 := (view_eye_position(view).z - height) / view_meters_per_pixel(view) / frame.d
	if q <= 1e-9 || !support.is_finite(h0) || h0 <= 0.0 {
		return {}, false
	}
	x_g := h0 * u / q
	y_g := h0 * (frame.d * frame.sin_p + v * frame.cos_p) / q - frame.d * frame.sin_p
	norm_reach := support.hypot(x_g, y_g) / anchor_reach_unit(view)

	weight := f64(1.0)
	if changes_bearing {
		weight = support.min_num(
			weight,
			smoothstep(PIVOT_BEARING_CENTERED_REACH, PIVOT_BEARING_EXACT_REACH, norm_reach),
		)
	}
	if changes_pitch {
		weight = support.min_num(
			weight,
			smoothstep(PIVOT_PITCH_CENTERED_SENSITIVITY, PIVOT_PITCH_EXACT_SENSITIVITY, norm_reach / q),
		)
		q_far := math.cos(max_mercator_horizon_angle())
		weight = support.min_num(weight, smoothstep(q_far, q_far * 2.5, q))
	}
	if weight <= 0.0 {
		return {}, false
	} else if weight >= 1.0 {
		return anchor^, true
	}
	return frame.center + (anchor^ - frame.center) * weight, true
}

@(private)
sees_plane :: proc(view: ^View, point: ^Screen_Coordinate, height: f64) -> bool {
	if view_is_globe(view) {
		above :=
			linalg.length(view_globe_camera_position(view)) >
			1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
		return above && vertical_perspective_projection_screen_coordinate_hits_globe(view, point, height)
	}
	near, far := view_line_of_sight(view, point) or_return
	return far.z < near.z && far.z <= height && height < near.z && view_has_lat_lng_at(view, point, height)
}
