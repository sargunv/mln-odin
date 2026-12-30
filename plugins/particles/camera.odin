package mln_plugins_particles

// Dual-octave world-locked 3D volume lattice and camera-relative clip-space
// basis for `org.maplibre.mlnrs.plugin.particle-overlay`.

import "core:math"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

@(private = "file")
EXTENT :: f64(mln_plugin.TILE_EXTENT)
@(private)
TILE_SIZE :: f64(512.0)

// Reference viewport area in logical px² for `particle-density` (100 × 100 px).
@(private)
DENSITY_CELL_AREA :: f64(10_000.0)

// Minimum per-octave quantized instance count to avoid churn at tiny counts.
@(private)
MIN_OCTAVE_CAPACITY :: u32(32)

// Converts `particle-density` (visible particles per 100×100 logical px of
// viewport) into a capped per-octave 3D volume slot count, compensating for
// the fraction of the camera-attached cube that lies inside the view frustum.
@(private, require_results)
target_count_for_viewport :: proc(density: f32, viewport_w, viewport_h, cam_dist: f64) -> f32 {
	if !support.is_finite(density) || density <= 0.0 {
		return 0.0
	}
	w := support.max_num(viewport_w, 1.0)
	h := support.max_num(viewport_h, 1.0)
	visible := f64(density) * (w * h) / DENSITY_CELL_AREA
	// Fraction of the cubic lattice (side B) that falls inside the visible
	// frustum after box-wall and near-camera attenuation: ~0.16 * W*H / d^2.
	d := support.max_num(cam_dist, 1.0)
	frustum_share := support.clamp_nan(0.16 * (w * h) / (d * d), 0.03, 0.5)
	return support.clamp_nan(f32(visible / frustum_share), 0.0, MAX_OCTAVE_COUNT)
}

// Number of GPU instances to draw for a dual-octave overlay with `target_count`
// active slots per octave.
//
// Quantizes per-octave capacity to powers of two so smooth density transitions
// and viewport resizes rarely recreate the GPU mesh, while the shader's prefix
// ramp smoothly fades slots above `target_count`.
@(private, require_results)
quantized_instance_count :: proc(target_count: f32) -> u32 {
	c := support.clamp_nan(target_count, 0.0, MAX_OCTAVE_COUNT)
	if c <= 0.0 {
		return 0
	}
	ramp_half := support.max_num(0.0625 * c, 0.5)
	needed := support.saturating_cast(u32, support.clamp_nan(support.ceil(c - 0.5 + ramp_half), 1.0, MAX_OCTAVE_COUNT))
	octave_cap := clamp(
		u32(math.next_power_of_two(int(needed))),
		MIN_OCTAVE_CAPACITY,
		support.saturating_cast(u32, MAX_OCTAVE_COUNT),
	)
	return 2 * octave_cap
}

// Camera view forward unit vector in local `(east, north, up)` coordinates.
@(private, require_results)
camera_forward_enu :: proc(angle_rad, pitch_rad: f64) -> [3]f32 {
	bearing := -angle_rad
	sb, cb := support.sin_cos(bearing)
	sp, cp := support.sin_cos(pitch_rad)
	return {f32(sb * sp), f32(cb * sp), f32(-cp)}
}

// Camera-relative clip-space basis `(C, X, Y, Z)` plus globe tile anchor
// parameters for `org.maplibre.mlnrs.plugin.particle-overlay`.
@(private)
Camera_Basis :: struct {
	center_tile:   mln_plugin.Draw_Tile_Id,
	c:             [4]f32,
	x:             [4]f32,
	y:             [4]f32,
	z:             [4]f32,
	// Eye anchor in `center_tile` coordinates: `(eye_tile_x, eye_tile_y, eye_alt_m, tu_per_px)`.
	anchor_geo:    [4]f32,
	// Ground meters per logical ground pixel (used for globe elevation offsets).
	m_per_px:      f32,
	// Eye altitude above sea level in logical px (`>= 0`), or `< 0` when
	// sea-level clipping is disabled (3D terrain uses `ground_depth`).
	ground_clip_z: f32,
}

// Dual-octave world-locked volume lattice parameters computed in `f64`.
@(private)
Volume_Lattice :: struct {
	// `(forward_enu.x, forward_enu.y, forward_enu.z, box_px)`.
	eye:     [4]f32,
	// Pool 0: `(phase_east, phase_north, phase_up, scale0)`.
	pool0:   [4]f32,
	// Pool 1: `(phase_east, phase_north, phase_up, scale1)`.
	pool1:   [4]f32,
	// `(weight0, weight1)`.
	weights: [2]f32,
}

// Computes the dual-octave world-locked lattice from camera state.
//
// Even and odd pools anchor at alternating integer zooms (`z0`, `z1`) and
// crossfade smoothly across zoom so neither pool pops at an integer zoom
// boundary.
@(private, require_results)
volume_lattice :: proc(
	zoom: f64,
	eye_world: [3]f64,
	meters_per_world_unit: f64,
	box_px: f64,
	angle_rad: f64,
	pitch_rad: f64,
) -> Volume_Lattice {
	zf := support.floor(zoom)
	frac := support.clamp_nan(zoom - zf, 0.0, 1.0)
	is_even := support.rem_euclid(support.saturating_cast(i64, zf), 2) == 0
	z0, w0, z1, w1: f64
	if is_even {
		z0, w0, z1, w1 = zf, 1.0 - frac, zf + 1.0, frac
	} else {
		z0, w0, z1, w1 = zf + 1.0, frac, zf, 1.0 - frac
	}

	m_per_world := support.max_num(meters_per_world_unit, 1e-6)
	pool :: proc(z_anchor, zoom: f64, eye_world: [3]f64, m_per_world, box_px: f64) -> [4]f32 {
		world_size_k := TILE_SIZE * support.exp2(z_anchor)
		box_world := support.max_num(box_px / world_size_k, 1e-12)
		box_meters := support.max_num(box_world * m_per_world, 1e-6)
		pe := support.rem_euclid(eye_world[0] / box_world, 1.0)
		pn := support.rem_euclid(-eye_world[1] / box_world, 1.0)
		pu := support.rem_euclid(eye_world[2] / box_meters, 1.0)
		scale := support.exp2(zoom - z_anchor)
		return {f32(pe), f32(pn), f32(pu), f32(scale)}
	}

	fwd := camera_forward_enu(angle_rad, pitch_rad)
	return {
		eye = {fwd[0], fwd[1], fwd[2], f32(box_px)},
		pool0 = pool(z0, zoom, eye_world, m_per_world, box_px),
		pool1 = pool(z1, zoom, eye_world, m_per_world, box_px),
		weights = {f32(w0), f32(w1)},
	}
}

@(private = "file")
col :: proc(m: ^[16]f32, c_: int) -> [4]f32 {
	i := c_ * 4
	return {m[i], m[i + 1], m[i + 2], m[i + 3]}
}

// Computes the clip-space basis, globe tile anchor, and world-locked
// dual-octave lattice for one `org.maplibre.mlnrs.plugin.particle-overlay` frame.
@(private, require_results)
overlay_camera_state :: proc(frame: ^mln_plugin.Frame) -> (basis: Camera_Basis, lattice: Volume_Lattice) {
	view := mln_plugin.frame_view(frame)
	vinfo := mln_plugin.view_info(view)
	finfo := mln_plugin.frame_info(frame)
	ratio := f64(support.max_num(finfo.pixel_ratio, 1e-6))
	viewport_w := f64(finfo.width) / ratio
	viewport_h := f64(finfo.height) / ratio

	zoom_u := u32(vinfo.integer_zoom)
	tiles := f64(u32(1) << zoom_u)
	center_unwrapped_wx, center_wy, center_err := mln_plugin.view_world_from_lat_lng(view, vinfo.center)
	if center_err != nil || !support.is_finite(center_unwrapped_wx) || !support.is_finite(center_wy) {
		center_unwrapped_wx, center_wy = 0.5, 0.5
	}
	wrap: i32
	if vinfo.world_wraps {
		wrap = support.saturating_cast(
			i32,
			support.clamp_nan(support.floor(center_unwrapped_wx), f64(min(i16)), f64(max(i16))),
		)
	}
	center_wx := center_unwrapped_wx - f64(wrap)
	last := support.saturating_cast(u32, tiles) - 1
	cx := min(support.saturating_cast(u32, support.max_num(center_wx * tiles, 0.0)), last)
	cy := min(support.saturating_cast(u32, support.max_num(center_wy * tiles, 0.0)), last)
	center_tile := mln_plugin.Draw_Tile_Id(mln_plugin.tile_id_unwrapped(wrap, zoom_u, cx, cy))

	eye := mln_plugin.view_eye_world(view)
	world_size := TILE_SIZE * support.exp2(vinfo.zoom)
	m_per_world := support.max_num(mln_plugin.view_height_meters_per_world_unit(view), 1e-6)
	meters_per_px := support.max_num(m_per_world / world_size, 1e-9)
	box_px := support.max_num(
		support.max_num(vinfo.camera_to_center_distance, support.max_num(viewport_w, viewport_h)),
		256.0,
	)

	lattice = volume_lattice(vinfo.zoom, eye, m_per_world, box_px, vinfo.angle_rad, vinfo.pitch_rad)

	// Shortest wrapped longitudinal delta keeps the globe tile anchor continuous
	// across the antimeridian while `center_tile` carries the unwrapped world copy.
	d_wx := support.rem_euclid(eye[0] - center_unwrapped_wx, 1.0)
	if d_wx > 0.5 {
		d_wx -= 1.0
	}
	eye_tile_x := ((center_wx + d_wx) * tiles - f64(cx)) * EXTENT
	eye_tile_y := (eye[1] * tiles - f64(cy)) * EXTENT
	tu_per_px := EXTENT / (TILE_SIZE * support.exp2(vinfo.zoom - f64(zoom_u)))

	m := mln_plugin.frame_camera_relative_projection(frame, eye, false)
	inv_world := f32(1.0 / world_size)
	ground_clip_z: f32 = -1.0 if finfo.has_ground else f32(support.max_num(eye[2] / meters_per_px, 0.0))
	basis = {
		center_tile   = center_tile,
		c             = col(&m, 3),
		x             = col(&m, 0) * inv_world,
		y             = col(&m, 1) * -inv_world,
		z             = col(&m, 2) * f32(meters_per_px),
		anchor_geo    = {f32(eye_tile_x), f32(eye_tile_y), f32(eye[2]), f32(tu_per_px)},
		m_per_px      = f32(meters_per_px),
		ground_clip_z = ground_clip_z,
	}

	return basis, lattice
}
