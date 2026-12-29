package mln_engine

import "core:c/libc"
import "core:math"
import mln_style "mln:style"
import "mln:support"

// The pitch at which Mercator's horizon reaches the top of the screen, in
// degrees.
@(private)
MAX_MERCATOR_HORIZON_ANGLE_DEGREES :: f64(89.25)

@(private = "file")
ASSUMED_MAX_FEATURE_HEIGHT_METERS :: f64(500.0)
@(private = "file")
TILE_CULLING_HORIZON_ONSET_DEGREES :: f64(15.0)

@(private = "file")
integral_of_cos_x_by_p :: proc(p: f64, x1: f64, x2: f64) -> f64 {
	NUM_POINTS :: i32(10)
	sum := f64(0.0)
	dx := (x2 - x1) / f64(NUM_POINTS)
	for i in 0 ..< NUM_POINTS {
		x := x1 + (f64(i) + 0.5) / f64(NUM_POINTS) * (x2 - x1)
		sum += dx * math.pow(math.cos(x), p)
	}
	return sum
}

// How many zoom levels apart the tiles at the bottom of the screen and at
// the horizon may be, at the steepest pitch.
@(private = "file")
MAX_ZOOM_LEVELS_ON_SCREEN :: f64(9.314)

// How many times the tiles of an unpitched view a pitched view may load
// before its tiles' zooms drop to keep the count within that.
@(private = "file")
TILE_COUNT_MAX_MIN_RATIO :: f64(3.0)

// How many zoom levels a tile's zoom may be from the one its size on screen
// calls for before a cover picks it another, unless the map sets it
// (`Tile_Settings.lod_zoom_tolerance`): a little over the levels between
// the center and the top edge of a view pitched 60 degrees, so that a view
// up to that pitch shows its tiles at one zoom, but for the far corners of
// a very wide one. Past that pitch it keeps about as many tiles at the
// nominal zoom as a view pitched 60 degrees shows.
DEFAULT_ZOOM_TOLERANCE :: f64(2.5)

// The zoom each tile of a view loads at.
//
// A tile's size on screen calls for a zoom: finer than the zoom asked for
// at the view's center where the camera is nearer the tile, coarser toward
// the horizon, under a total tile budget. A tile keeps the center's zoom
// while the zoom it calls for is within the tolerance of it, and past that
// loads the tolerance nearer the center's zoom than the one it calls for.
// Every cover of a view picks its tiles' zooms with it.
@(private)
Tile_Zoom_Function :: struct {
	requested_center_zoom:       f64,
	tolerance:                   f64,
	// The camera's height over the center, and its distance to it, in one
	// unit.
	distance_z:                  f64,
	distance_to_center_3d:       f64,
	pitch_tile_loading_behavior: f64,
	// What the field of view scales every tile's distance by.
	fov_scale:                   f64,
	// The zoom levels the view's tile budget takes off every tile.
	budget:                      f64,
}

// The function for a view whose camera, of `camera_vertical_fov_degrees`,
// is `distance_z` above its center and `distance_to_center_3d` from it,
// in one unit. `requested_center_zoom` is the zoom asked for at the
// center, and `tolerance` how many zoom levels a tile's zoom may be
// from the one its size on screen calls for: 0 loads every tile at
// that zoom, and infinity every tile at the center's.
@(private, require_results)
tile_zoom_function_make :: proc(
	camera_vertical_fov_degrees: f64,
	tolerance: f64,
	requested_center_zoom: f64,
	distance_z: f64,
	distance_to_center_3d: f64,
) -> Tile_Zoom_Function {
	// A tolerance that isn't a number is none.
	tolerance := tolerance
	tolerance = support.max_num(tolerance, 0.0)
	if math.is_inf(tolerance) {
		return {
			requested_center_zoom = requested_center_zoom,
			tolerance = tolerance,
			distance_z = distance_z,
			distance_to_center_3d = distance_to_center_3d,
			fov_scale = 1.0,
		}
	}
	half_fov := mln_style.deg2rad(camera_vertical_fov_degrees / 2.0)
	pitch_tile_loading_behavior :=
		2.0 *
		((MAX_ZOOM_LEVELS_ON_SCREEN - 1.0) /
					libc.log2(
						math.cos(mln_style.deg2rad(MAX_MERCATOR_HORIZON_ANGLE_DEGREES - camera_vertical_fov_degrees)) /
						math.cos(mln_style.deg2rad(MAX_MERCATOR_HORIZON_ANGLE_DEGREES)),
					) -
				1.0)
	tile_count_pitch0 := 2.0 * integral_of_cos_x_by_p(pitch_tile_loading_behavior - 1.0, 0.0, half_fov)
	center_pitch := libc.acos(support.min_num(1.0, distance_z / distance_to_center_3d))
	highest_pitch := support.min_num(mln_style.deg2rad(MAX_MERCATOR_HORIZON_ANGLE_DEGREES), center_pitch + half_fov)
	lowest_pitch := support.min_num(highest_pitch, center_pitch - half_fov)
	tile_count := integral_of_cos_x_by_p(pitch_tile_loading_behavior - 1.0, lowest_pitch, highest_pitch)
	return {
		requested_center_zoom = requested_center_zoom,
		tolerance = tolerance,
		distance_z = distance_z,
		distance_to_center_3d = distance_to_center_3d,
		pitch_tile_loading_behavior = pitch_tile_loading_behavior,
		fov_scale = support.max_num(0.5, math.cos(half_fov)),
		budget = libc.log2(support.max_num(1.0, tile_count / tile_count_pitch0 / TILE_COUNT_MAX_MIN_RATIO)) / 2.0,
	}
}

// The zoom that the size on screen of a tile `distance_to_tile_2d` from
// the camera along the ground calls for, unrounded.
@(private, require_results)
tile_zoom_function_called_for :: proc(self: ^Tile_Zoom_Function, distance_to_tile_2d: f64) -> f64 {
	this_tile_pitch := libc.atan2(distance_to_tile_2d, self.distance_z)
	distance_to_tile_3d := libc.hypot(distance_to_tile_2d, self.distance_z)
	return(
		self.requested_center_zoom +
		tile_zoom_function_perspective_offset(self, distance_to_tile_3d, math.cos(this_tile_pitch)) \
	)
}

// The perspective offset in zoom levels (distance, viewing angle, and
// tile budget) for a tile at `distance_to_tile_3d` from the camera viewed
// at an angle whose cosine is `cos_incidence` (`1.0` straight down,
// approaching `0.0` at the horizon).
@(private, require_results)
tile_zoom_function_perspective_offset :: proc(
	self: ^Tile_Zoom_Function,
	distance_to_tile_3d: f64,
	cos_incidence: f64,
) -> f64 {
	return(
		libc.log2(self.distance_to_center_3d / distance_to_tile_3d / self.fov_scale) +
		self.pitch_tile_loading_behavior * libc.log2(cos_incidence) / 2.0 -
		self.budget \
	)
}

// The zoom to load a tile `distance_to_tile_2d` from the camera along
// the ground at, unrounded.
@(private, require_results)
tile_zoom_function_zoom_for :: proc(self: ^Tile_Zoom_Function, distance_to_tile_2d: f64) -> f64 {
	if math.is_inf(self.tolerance) {
		return self.requested_center_zoom
	}
	called_for := tile_zoom_function_called_for(self, distance_to_tile_2d)
	off := called_for - self.requested_center_zoom
	// Not `called_for - off` within the tolerance: a level camera over
	// the tile calls for an infinite zoom, which an infinite tolerance
	// holds too.
	if abs(off) <= self.tolerance {
		return self.requested_center_zoom
	}
	return called_for - math.copy_sign(self.tolerance, off)
}

// The zoom to load a globe tile at `distance_to_tile_3d` and
// `cos_incidence` when its latitude scale shifts its baseline by
// `latitude_offset` zoom levels relative to the center.
//
// Perspective foreshortening is absorbed up to `tolerance`, as on a flat
// map; an infinite tolerance keeps every tile at the center's zoom.
@(private, require_results)
tile_zoom_function_zoom_for_sphere :: proc(
	self: ^Tile_Zoom_Function,
	distance_to_tile_3d: f64,
	cos_incidence: f64,
	latitude_offset: f64,
) -> f64 {
	if math.is_inf(self.tolerance) {
		return self.requested_center_zoom
	}
	baseline := self.requested_center_zoom + latitude_offset
	off := tile_zoom_function_perspective_offset(self, distance_to_tile_3d, cos_incidence)
	if abs(off) <= self.tolerance {
		return baseline
	}
	return baseline + off - math.copy_sign(self.tolerance, off)
}

// How high above the ground tiles are culled, in meters, so content raised
// off a tile, such as a building, keeps the tile while it stands in view
// after the tile's ground has left it. Tiles get room for
// `max_content_elevation`, the tallest content the source is known to hold,
// and near the bottom of a steeply pitched view for the tallest feature they
// might hold, whose height isn't known before their tiles load. Both start
// from `center_elevation`, the terrain height under the map center, zero
// without terrain.
@(private, require_results)
elevation_for_tile_culling :: proc(
	pitch_degrees: f64,
	fov_degrees: f64,
	center_elevation: f64,
	max_content_elevation: f64,
) -> f64 {
	bottom_edge_degrees_above_horizontal := MAX_MERCATOR_HORIZON_ANGLE_DEGREES - pitch_degrees - fov_degrees / 2.0
	proximity :=
		(TILE_CULLING_HORIZON_ONSET_DEGREES - bottom_edge_degrees_above_horizontal) /
		TILE_CULLING_HORIZON_ONSET_DEGREES
	proximity_to_horizon := support.clamp_nan(proximity, 0.0, 1.0)
	return(
		center_elevation +
		support.max_num(max_content_elevation, proximity_to_horizon * ASSUMED_MAX_FEATURE_HEIGHT_METERS) \
	)
}
