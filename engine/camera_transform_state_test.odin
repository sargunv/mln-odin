#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

place :: proc(latitude, longitude: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "%v, %v is no location", latitude, longitude)
	return location
}

unwrapped :: proc(latitude, longitude: f64) -> mln_style.Unwrapped_Lat_Lng {
	location, err := mln_style.unwrapped_lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "%v, %v is no location", latitude, longitude)
	return location
}

// Takes ownership of `map_view`; free the state with `transform_state_destroy`.
to_state :: proc(map_view: Map_View) -> Transform_State {
	map_view := map_view
	defer map_view_destroy(&map_view)
	state, err := map_view_to_state(&map_view)
	fmt.assertf(err == nil, "the view has no state")
	return state
}

set_limits :: proc(state: ^Transform_State, limits: Camera_Limits) {
	fmt.assertf(transform_state_set_limits(state, limits) == nil, "limits refused: %v", limits)
}

allow_any_pitch :: proc(state: ^Transform_State) {
	limits := state.limits
	limits.max_pitch = f64(180.0)
	set_limits(state, limits)
}

// A 512 by 512 view at `pitch` degrees, looking north. Free it with
// `transform_state_destroy`, as the states of the other helpers.
pitched :: proc(pitch: f64) -> Transform_State {
	camera := CAMERA_DEFAULT
	camera.center = place(0.0, -60.0)
	camera.zoom = 5.0
	camera.pitch = pitch
	camera.fov = mln_style.rad2deg(DEFAULT_FOV)
	return to_state(
		{
			camera = camera,
			extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_mercator(),
		},
	)
}

// A point of the ground: its row from the top of the view and its clip z over
// w.
Ground_Point :: struct {
	row:   f64,
	depth: f64,
}

// The ground north of the center through `state`'s projection matrix,
// every hundredth of a degree up to 85 degrees north: each point's row
// from the top of the view, and its clip z over w. In temp memory.
meridian :: proc(state: ^Transform_State) -> []Ground_Point {
	view := &state.view
	proj_matrix := view_projection_matrix_with(view, 1.0, false)
	height := f64(view_size(view).height)
	ground := make([dynamic]Ground_Point, 0, 8500, context.temp_allocator)
	for step in 0 ..< 8500 {
		lat_lng := place(f64(step) / 100.0, -60.0)
		point := mln_style.world_mapping_project(&mln_style.mercator, &lat_lng, view_scale(view))
		clip := glam.d_mat4_mul_vec4(proj_matrix, {point.x, point.y, 0.0, 1.0})
		append(&ground, Ground_Point{(1.0 - clip.y / clip.w) / 2.0 * height, clip.z / clip.w})
	}
	return ground[:]
}

// Whether all the `ground` below `row` is nearer than the far plane.
nearer_than_the_far_plane :: proc(ground: []Ground_Point, row: f64) -> bool {
	for point in ground {
		if point.row > row && !(point.depth < 1.0) {
			return false
		}
	}
	return true
}

// How many points of the `ground` draw above `row`, and whether all of them
// draw in the view and past the far plane.
past_the_far_plane :: proc(ground: []Ground_Point, row: f64) -> (count: int, all_past: bool) {
	all_past = true
	for point in ground {
		if point.row < row {
			count += 1
			all_past &&= point.row > 0.0 && point.depth > 1.0
		}
	}
	return count, all_past
}

// At high pitch the far plane ends the map at the flat map's horizon, below
// the top of the view: the ground drawn below the horizon is nearer
// than the far plane, and the ground drawn above it, up to the flat
// map's geometric horizon, is past it.
@(test)
camera__transform_state__transform_state_test__the_map_ends_at_the_horizon :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := pitched(85.0)
	defer transform_state_destroy(&state)
	testing.expect(t, view_shows_horizon(&state.view))
	horizon_row := 256.0 - view_mercator_horizon(&state.view)
	ground := meridian(&state)
	testing.expect(t, nearer_than_the_far_plane(ground, horizon_row))
	past, all_past := past_the_far_plane(ground, horizon_row - 1.0)
	testing.expect(t, past != 0)
	testing.expect(t, all_past)
}

// The far plane ends the ground where the sky starts, with sea-level terrain
// too. Bottom padding moves both up the view with the map's center. Top
// padding leaves both in place, unless that is past 89.25 degrees from
// straight down.
@(test)
camera__transform_state__transform_state_test__padding_moves_the_map_s_end_with_the_sky_s_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The top and bottom padding.
	paddings := [?][2]f64{{0.0, 40.0}, {0.0, 160.0}, {0.0, 300.0}, {40.0, 0.0}}
	for padding in paddings {
		top, bottom := padding[0], padding[1]
		state := pitched(85.0)
		defer transform_state_destroy(&state)
		insets := Edge_Insets {
			top    = top,
			left   = 0.0,
			bottom = bottom,
			right  = 0.0,
		}
		transform_state_set_padding(&state, &insets)
		view := &state.view
		center_row := 256.0 + (top - bottom) / 2.0
		farthest := view_camera_to_center_distance(view) * support.tan(mln_style.deg2rad(89.25 - 85.0))
		end_row := max(min(center_row, 256.0) - view_mercator_horizon(view), center_row - farthest)
		testkit.expect_relative_eq(t, 256.0 - view_sky_horizon(view), end_row, max_relative = 1e-12)
		elevations := [?]Maybe(f64){nil, 0.0}
		for min_elevation in elevations {
			transform_state_set_terrain_min_elevation(&state, min_elevation)
			ground := meridian(&state)
			testing.expectf(
				t,
				nearer_than_the_far_plane(ground, end_row + 1.0),
				"padding %v top, %v bottom, %v",
				top,
				bottom,
				min_elevation,
			)
			past, all_past := past_the_far_plane(ground, end_row - 1.0)
			testing.expectf(t, past != 0, "padding %v top, %v bottom, %v", top, bottom, min_elevation)
			testing.expectf(
				t,
				all_past,
				"padding %v top, %v bottom, %v: ground past row %v",
				top,
				bottom,
				min_elevation,
				end_row,
			)
		}
	}
}

// Below about 68 degrees of pitch the horizon is above the top of the
// view, and the far plane reaches the ground at the top.
@(test)
camera__transform_state__transform_state_test__the_map_fills_the_view_at_lower_pitch :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := pitched(60.0)
	defer transform_state_destroy(&state)
	testing.expect(t, view_mercator_horizon(&state.view) > 256.0)
	testing.expect(t, !view_shows_horizon(&state.view))
	ground := meridian(&state)
	in_view_is_near, any_above := true, false
	for point in ground {
		if point.row >= 0.0 {
			in_view_is_near &&= point.depth < 1.0
		}
		any_above ||= point.row < 0.0
	}
	testing.expect(t, in_view_is_near)
	testing.expect(t, any_above)
}

@(test)
camera__transform_state__transform_state_test__a_negative_pitch_draws_as_the_same_camera_upright__pitch_1_3_0 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_negative_pitch_draws_as_the_same_camera_upright(t, 3.0)
}

@(test)
camera__transform_state__transform_state_test__a_negative_pitch_draws_as_the_same_camera_upright__pitch_2_12_0 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_negative_pitch_draws_as_the_same_camera_upright(t, 12.0)
}

@(test)
camera__transform_state__transform_state_test__a_negative_pitch_draws_as_the_same_camera_upright__pitch_3_85_0 :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_negative_pitch_draws_as_the_same_camera_upright(t, 85.0)
}

// A negative pitch leans the camera toward the bottom of the view, as the
// positive pitch does with the map turned and the view rolled half a turn:
// the two show each point in the same place, end the map at the same
// horizon and far plane.
a_negative_pitch_draws_as_the_same_camera_upright :: proc(t: ^testing.T, pitch: f64) {
	leaning_state := pitched(-pitch)
	defer transform_state_destroy(&leaning_state)
	turned_view := view_map_view(&leaning_state.view, 1.0)
	turned_view.camera.pitch = pitch
	turned_view.camera.bearing = 180.0
	turned_view.camera.roll = 180.0
	turned_state := to_state(turned_view)
	defer transform_state_destroy(&turned_state)
	leaning, turned := &leaning_state.view, &turned_state.view

	testkit.expect_relative_eq(t, view_far_z(leaning), view_far_z(turned), max_relative = 1e-12)
	testkit.expect_relative_eq(t, view_mercator_horizon(leaning), view_mercator_horizon(turned), max_relative = 1e-12)
	testing.expect_value(t, view_shows_horizon(leaning), view_shows_horizon(turned))
	for row in 0 ..= 8 {
		for column in 0 ..= 8 {
			pixel := Screen_Coordinate{64.0 * f64(column), 64.0 * f64(row)}
			// The sky shows no ground.
			lat_lng, err := view_screen_coordinate_to_lat_lng(turned, &pixel, .Unwrapped)
			if err != nil {
				continue
			}
			on_ground := view_lat_lng_to_screen_coordinate(turned, &lat_lng)
			if support.hypot(on_ground.x - pixel.x, on_ground.y - pixel.y) > 1e-6 {
				continue
			}
			at := view_lat_lng_to_screen_coordinate(leaning, &lat_lng)
			testing.expectf(t, support.hypot(at.x - pixel.x, at.y - pixel.y) < 1e-6, "%v drawn at %v", pixel, at)
		}
	}
}

// The globe's `asinh(tan(φ))` and the Mercator branch's
// `0.5 * ln((1 + sin φ) / (1 - sin φ))` give the same y inside the
// Mercator range, so the center doesn't jump when the projection
// changes.
@(test)
camera__transform_state__transform_state_test__globe_and_mercator_latitude_to_y_agree :: proc(t: ^testing.T) {
	testkit.begin(t)
	latitudes := [?]f64{-mln_style.LATITUDE_MAX, -60.0, -1e-9, 0.0, 30.0, 80.0, mln_style.LATITUDE_MAX}
	for latitude in latitudes {
		phi := mln_style.deg2rad(latitude)
		globe := support.asinh(support.tan(phi))
		f := math.sin(phi)
		mercator := 0.5 * support.ln((1.0 + f) / (1.0 - f))
		testkit.expect_abs_diff_eq(t, f64(globe), f64(mercator), epsilon = 1e-12)
	}
}

@(test)
camera__transform_state__transform_state_test__a_center_too_far_to_place_leaves_the_camera_unchanged :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := pitched(30.0)
	defer transform_state_destroy(&state)
	center := view_center(&state.view, .Unwrapped)
	zoom := view_zoom(&state.view)
	projection := view_projection_matrix(&state.view)
	far := unwrapped(0.0, max(f64))
	transform_state_set_lat_lng_zoom(&state, &far, 22.0)
	testing.expect_value(t, center, view_center(&state.view, .Unwrapped))
	testing.expect_value(t, zoom, view_zoom(&state.view))
	testing.expect_value(t, projection, view_projection_matrix(&state.view))
}

// A center read back wrapped from inside bounds across the antimeridian
// goes back where it was.
@(test)
camera__transform_state__transform_state_test__a_wrapped_center_read_back_inside_bounds_across_the_antimeridian_stays :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	set_lat_lng_zoom: proc(state: ^Transform_State, lat_lng: ^mln_style.Unwrapped_Lat_Lng, zoom: f64) =
		transform_state_set_lat_lng_zoom
	bounds := mln_style.lat_lng_bounds_hull(place(-40.0, 170.0), place(40.0, 210.0))
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	limits := state.limits
	limits.bounds = bounds
	set_limits(&state, limits)
	inside := unwrapped(0.0, 195.0)
	set_lat_lng_zoom(&state, &inside, 4.0)

	read_back := view_center(&state.view, .Wrapped)
	nearest := mln_style.lat_lng_bounds_nearest_copy(&bounds, read_back)
	set_lat_lng_zoom(&state, &nearest, 5.0)

	view := &state.view
	testkit.expect_abs_diff_eq(t, -165.0, read_back.lon, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 195.0, view_center_unwrapped(view).lon, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 5.0, view_zoom(view), epsilon = 1e-9)
}

// The setters that take a number, and a pose whose scale is one.
Setter :: enum {
	Constrained_Scale,
	Bearing,
	Field_Of_View,
	Roll,
	Pitch,
	Oblique_X,
	Oblique_Y,
	Min_Zoom,
	Max_Zoom,
	Min_Pitch,
	Max_Pitch,
	Center_Altitude,
	Zoom,
	Longitude,
	Free_Camera_Position,
	Free_Camera_Altitude,
	Free_Camera_Orientation,
	Edge_Insets,
	Frustum_Offset,
	Move_Anchor,
}

set_number :: proc(s: ^Transform_State, setter: Setter, v: f64) {
	limits := s.limits
	insets := Edge_Insets {
		top    = v,
		left   = v,
		bottom = v,
		right  = v,
	}
	switch setter {
	case .Constrained_Scale:
		pose := view_params(&s.view).pose
		pose.scale = v
		transform_state_commit_pose(s, pose, {.Zoom}, AXIS_REGIMES_RESTING, nil)
	case .Bearing:
		transform_state_set_bearing_rad(s, v)
	case .Field_Of_View:
		transform_state_set_fov(s, v)
	case .Roll:
		transform_state_set_roll(s, v)
	case .Pitch:
		transform_state_set_pitch(s, v)
	case .Oblique_X:
		transform_state_set_camera_projection(s, Camera_Projection_Oblique{height_offset = {v, -1.0}})
	case .Oblique_Y:
		transform_state_set_camera_projection(s, Camera_Projection_Oblique{height_offset = {0.0, v}})
	case .Min_Zoom:
		limits.min_zoom = v
		_ = transform_state_set_limits(s, limits)
	case .Max_Zoom:
		limits.max_zoom = v
		_ = transform_state_set_limits(s, limits)
	case .Min_Pitch:
		limits.min_pitch = v
		_ = transform_state_set_limits(s, limits)
	case .Max_Pitch:
		limits.max_pitch = v
		_ = transform_state_set_limits(s, limits)
	case .Center_Altitude:
		transform_state_set_center_altitude(s, v)
	case .Zoom:
		lat_lng := unwrapped(10.0, 10.0)
		transform_state_set_lat_lng_zoom(s, &lat_lng, v)
	case .Longitude:
		if lat_lng, err := mln_style.unwrapped_lat_lng_make(0.0, v); err == nil {
			transform_state_set_lat_lng_zoom(s, &lat_lng, 22.0)
		}
	case .Free_Camera_Position:
		transform_state_set_free_camera_options(s, &Free_Camera_Options{position = [3]f64{v, v, v}})
	case .Free_Camera_Altitude:
		transform_state_set_free_camera_options(s, &Free_Camera_Options{position = [3]f64{0.5, 0.5, v}})
	case .Free_Camera_Orientation:
		options := Free_Camera_Options {
			orientation = glam.d_quat_from_xyzw(v, 0.0, 0.0, 1.0),
		}
		transform_state_set_free_camera_options(s, &options)
	case .Edge_Insets:
		transform_state_set_padding(s, &insets)
	case .Frustum_Offset:
		transform_state_set_frustum_offset(s, &insets)
	case .Move_Anchor:
		lat_lng := place(1.0, 1.0)
		_ = transform_state_move_lat_lng(s, &lat_lng, &Screen_Coordinate{v, v})
	}
}

// Every setter that takes a number, given NaN, infinities and extreme finite
// values, on a flat map and a globe: the state's reads that return locations
// and matrices don't crash.
@(test)
camera__transform_state__transform_state_test__numbers_out_of_range_do_not_panic :: proc(t: ^testing.T) {
	testkit.begin(t)
	inf := math.inf_f64(1)
	values := [?]f64{math.nan_f64(), inf, -inf, max(f64), -max(f64), math.F64_MIN, 0.0, 1e300, -1e300}
	for globe in ([2]bool{false, true}) {
		for setter in Setter {
			for value in values {
				state := pitched(30.0)
				defer transform_state_destroy(&state)
				if globe {
					transform_state_set_projection(&state, view_projection_vertical_perspective())
				}
				set_number(&state, setter, value)
				view := &state.view
				center := view_center(view, .Unwrapped)
				near := place(1.0, 1.0)
				_ = view_lat_lng_near_center(view, &near)
				resolved := transform_state_resolve_pose(
					&state,
					view_params(view).pose,
					{.Center},
					AXIS_REGIMES_RESTING,
					nil,
				)
				resolved_pose_destroy(&resolved)
				_ = view_center_altitude(view)
				_ = view_projection_matrix(view)
				_ = view_free_camera_options(view)
				_ = view_lat_lng_to_screen_coordinate(view, &center)
				_, _ = view_screen_coordinate_to_lat_lng(view, &Screen_Coordinate{256.0, 256.0}, .Unwrapped)
			}
		}
	}
}

@(test)
camera__transform_state__transform_state_test__limits_apply_as_a_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := pitched(30.0)
	defer transform_state_destroy(&state)
	// A minimum above the current maximum takes a maximum above it at once.
	raised_ := state.limits
	raised_.min_zoom, raised_.max_zoom = 23.0, 24.0
	set_limits(&state, raised_)
	testing.expect_value(t, state.limits.min_zoom, 23.0)
	testing.expect_value(t, state.limits.max_zoom, 24.0)
	// Limits that leave the camera nowhere to go change nothing.
	crossed := state.limits
	crossed.min_zoom, crossed.max_zoom = 10.0, 5.0
	testing.expect(t, transform_state_set_limits(&state, crossed) != nil)
	// Even when clamping would make them meet.
	crossed_past_the_range := state.limits
	crossed_past_the_range.min_zoom, crossed_past_the_range.max_zoom = 27.0, 26.0
	testing.expect(t, transform_state_set_limits(&state, crossed_past_the_range) != nil)
	testing.expect(t, camera_limits_equal(&raised_, &state.limits))
	// Out of the range any map allows, they are clamped to it.
	wide := state.limits
	wide.min_zoom = -3.0
	wide.max_pitch = f64(200.0)
	set_limits(&state, wide)
	testing.expect_value(t, state.limits.min_zoom, 0.0)
	testing.expect_value(t, state.limits.max_pitch, Pitch_Limit(f64(180.0)))
}

@(test)
camera__transform_state__transform_state_test__moving_the_center_keeps_the_planets_size_unless_zoom_is_explicit :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	pan := pitched(0.0)
	defer transform_state_destroy(&pan)
	transform_state_set_projection(&pan, view_projection_vertical_perspective())
	explicit := transform_state_clone(&pan)
	defer transform_state_destroy(&explicit)
	radius := view_globe_radius(&pan.view)
	pose := transform_state_pose_at_center(&pan, place(60.0, -60.0))

	transform_state_commit_pose(&pan, pose, {.Center}, AXIS_REGIMES_RESTING, nil)
	transform_state_commit_pose(&explicit, pose, {.Center, .Zoom}, AXIS_REGIMES_RESTING, nil)

	panned := &pan.view
	testkit.expect_abs_diff_eq(t, view_center_unwrapped(panned).lat, 60.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, view_globe_radius(panned), radius, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, view_globe_radius(&explicit.view), 2.0 * radius, epsilon = 1e-9)
}

by_zoom :: proc(
	resolve: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection,
) -> Projection_Resolver {
	return Projection_Resolver_By_Zoom(support.arc_closure_from_proc(resolve))
}

@(test)
camera__transform_state__transform_state_test__a_clamped_zoom_uses_the_projection_and_center_allowed_at_the_landed_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	limits := camera_limits_default()
	limits.max_zoom = 2.0
	limits.bearing = Bearing_Limit_Locked_Below {
		min_zoom = 3.0,
		bearing  = 0.0,
	}
	set_limits(&state, limits)
	resolver := by_zoom(proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
		return view_projection_vertical_perspective() if zoom < 3.0 else view_projection_mercator()
	})
	transform_state_set_projection_resolver(&state, resolver, AXIS_REGIMES_RESTING)
	null_island := unwrapped(0.0, 0.0)
	transform_state_set_lat_lng_zoom(&state, &null_island, 2.0)

	// The target would be flat, where a full viewport cannot center this far north.
	transform_state_set_bearing_rad(&state, 0.5)
	transform_state_set_pitch(&state, 0.01)
	far_north := unwrapped(85.0, 0.0)
	transform_state_set_lat_lng_zoom(&state, &far_north, 4.0)
	// At the landed latitude the globe's apparent zoom permits both
	// angles. The initial flat projection at zoom two would clear them.
	view := &state.view
	testing.expect_value(t, view_bearing_rad(view), 0.5)
	testing.expect_value(t, view_pitch(view), 0.01)
	testing.expect_value(t, view_zoom(view), 2.0)
	testing.expect(t, view_is_globe(view))
	testkit.expect_abs_diff_eq(t, view_center_unwrapped(view).lat, 85.0, epsilon = 1e-9)
}

@(test)
camera__transform_state__transform_state_test__a_higher_flat_floor_can_cross_another_projection_boundary :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := transform_state_default()
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 512})
	resolver := by_zoom(proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
		return view_projection_mercator() if zoom >= 2.5 && zoom < 3.5 else view_projection_vertical_perspective()
	})
	transform_state_set_projection_resolver(&state, resolver, AXIS_REGIMES_RESTING)
	limits := camera_limits_default()
	limits.min_zoom = 4.0
	set_limits(&state, limits)
	// The globe at 60° reaches the apparent floor at public zoom 3.
	// The flat projection there raises it to 4, which is spherical again.
	lat_lng := unwrapped(60.0, 0.0)
	transform_state_set_lat_lng_zoom(&state, &lat_lng, 1.0)
	testing.expect_value(t, view_zoom(&state.view), 4.0)
	testing.expect(t, view_is_globe(&state.view))
}

@(test)
camera__transform_state__transform_state_test__a_maximum_zoom_below_the_least_zoom_the_view_allows_changes_nothing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The world fills a 768 pixel high view at zoom log2(768 / 512).
	state := pitched(0.0)
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 768})
	limits := state.limits
	limits.constrain_mode = .Height_Only
	set_limits(&state, limits)
	no_zoom := limits
	no_zoom.max_zoom = 0.0
	testing.expect(t, transform_state_set_limits(&state, no_zoom) != nil)
	testing.expect(t, camera_limits_equal(&limits, &state.limits))
	least_zoom := support.log2(f64(1.5))
	at_least := limits
	at_least.max_zoom = least_zoom
	set_limits(&state, at_least)
	testing.expect_value(t, state.limits.max_zoom, least_zoom)
}

@(test)
camera__transform_state__transform_state_test__equal_zoom_limits_just_below_the_least_zoom_the_view_allows_apply :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A 1024 pixel high view allows zoom 1, the scale that a zoom this close
	// to 1 rounds to.
	state := pitched(0.0)
	defer transform_state_destroy(&state)
	transform_state_set_size(&state, {512, 1024})
	zoom := 0.999_999_999_9
	limits := state.limits
	limits.constrain_mode = .Height_Only
	limits.min_zoom = zoom
	limits.max_zoom = zoom
	testing.expect(t, transform_state_set_limits(&state, limits) == nil)
}

// A 301 by 200 view of the Alps, level or with pitch, roll, padding and a
// center below sea level.
alpine :: proc(pitched: bool) -> Transform_State {
	center_altitude, pitch, roll, top: f64
	if pitched {
		center_altitude, pitch, roll, top = -800.0, 72.5, 9.0, 60.0
	}
	viewport := VIEWPORT_DEFAULT
	viewport.padding = Edge_Insets {
		top    = top,
		left   = 0.0,
		bottom = 10.0,
		right  = 25.0,
	}
	return to_state(
		{
			camera = {
				center = place(46.5, 7.9),
				center_altitude = center_altitude,
				focus = FOCUS_DEFAULT,
				zoom = 12.25,
				bearing = 20.0,
				pitch = pitch,
				roll = roll,
				fov = 37.0,
			},
			extent = Logical_Extent{size = {301, 200}, scale_factor = 1.0},
			viewport = viewport,
			projection = view_projection_mercator(),
		},
	)
}

// Without terrain the planes and matrices are those of the flat map, and a
// terrain that goes away restores them.
@(test)
camera__transform_state__transform_state_test__matrices_without_terrain_are_unchanged :: proc(t: ^testing.T) {
	testkit.begin(t)
	Expected :: struct {
		state:      Transform_State, // Owned.
		far_z:      f64,
		projection: [16]f64,
		clipped_z:  [4]f64,
	}
	// Each view's far plane, projection matrix, and the z row of its matrix
	// with the near plane at a tenth of the distance to the center.
	expected := [?]Expected {
		{
			alpine(false),
			301.857_181_237_032_25,
			{
				1.866_076_615_892_337_9,
				1.022_190_496_282_749_3,
				0.0,
				0.0,
				0.679_196_343_045_016_2,
				-2.808_445_306_917_968_7,
				0.0,
				0.0,
				0.007_508_877_260_565_23,
				-0.004_520_344_110_860_268,
				-0.091_007_877_558_885_29,
				-0.090_406_882_217_205_36,
				-3_028_316.878_903_641,
				1_147_156.446_909_028_3,
				298.848_628_475_551_95,
				298.868_496_274_289_27,
			},
			{0.0, 0.0, -0.109_624_258_666_032_52, 298.233_205_214_500_34},
		},
		{
			alpine(true),
			8_664.047_339_519_044,
			{
				1.784_059_983_608_735_4,
				0.661_384_306_806_117_8,
				0.326_265_714_345_566_5,
				0.326_190_408_187_028_27,
				0.833_051_235_020_185_3,
				-0.450_162_381_905_947_7,
				-0.896_407_682_906_675_9,
				-0.896_200_780_936_546_3,
				-0.024_527_372_501_201_117,
				0.261_315_976_530_130_6,
				-0.027_192_150_082_065_91,
				-0.027_185_873_797_813_42,
				-3_057_312.553_228_450_5,
				-463_638.868_611_956_83,
				366_423.121_184_385_4,
				366_340.545_969_311_15,
			},
			{0.328_381_368_228_238_8, -0.902_220_394_176_699_6, -0.027_368_476_233_941, 368_742.992_198_596_5},
		},
	}
	defer for &e in expected {
		transform_state_destroy(&e.state)
	}
	for &e in expected {
		for _ in 0 ..< 2 {
			view := &e.state.view
			testing.expect_value(t, view_near_z(view), 1.0)
			testkit.expect_relative_eq(t, e.far_z, view_far_z(view), max_relative = 1e-12)
			testkit.expect_relative_eq(
				t,
				e.projection,
				glam.d_mat4_to_cols_array(view_projection_matrix(view)),
				max_relative = 1e-12,
			)
			near_clipped := f64(support.saturating_cast(u16, 0.1 * view_camera_to_center_distance(view)))
			clipped := glam.d_mat4_row(view_projection_matrix_with(view, near_clipped, false), 2)
			testkit.expect_relative_eq(t, e.clipped_z, clipped, max_relative = 1e-12)

			before := view_clone(view)
			defer view_destroy(&before)
			transform_state_set_terrain_min_elevation(&e.state, -2000.0)
			testing.expect(t, view_far_z(&before) != view_far_z(&e.state.view))
			transform_state_set_terrain_min_elevation(&e.state, nil)
			testing.expect(t, view_equal(&before, &e.state.view))
		}
	}
}

// Meters scale as at the center, as the center's altitude does, so a point
// at the center's altitude draws at the focal point of the view, even where
// the camera is far from the center, over another latitude, or asymmetrically
// padded.
@(test)
camera__transform_state__transform_state_test__the_center_at_its_altitude_draws_at_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	camera_projections := [?]Camera_Projection{Camera_Projection_Perspective{}, camera_projection_oblique(0.4, -0.75)}
	paddings := [?]Edge_Insets{{}, Edge_Insets{top = 40.0, left = 100.0, bottom = 0.0, right = 0.0}}
	// The zoom and the center's altitude.
	centers := [?][2]f64{{0.0, 9000.0}, {3.0, -4000.0}, {14.0, 1200.0}}
	for camera_projection in camera_projections {
		for padding in paddings {
			for zoom_and_altitude in centers {
				zoom, center_altitude := zoom_and_altitude[0], zoom_and_altitude[1]
				camera := CAMERA_DEFAULT
				camera.center = place(20.0, 10.0)
				camera.center_altitude = center_altitude
				camera.zoom = zoom
				camera.pitch = 60.0
				camera.bearing = 45.0
				camera.fov = mln_style.rad2deg(DEFAULT_FOV)
				viewport := VIEWPORT_DEFAULT
				viewport.padding = padding
				viewport.camera_projection = camera_projection
				state := to_state(
					{
						camera = camera,
						extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
						viewport = viewport,
						projection = view_projection_mercator(),
					},
				)
				defer transform_state_destroy(&state)
				view := &state.view
				location := view_center(view, .Unwrapped)
				center := mln_style.world_mapping_project(&mln_style.mercator, &location, view_scale(view))
				offset := view_center_offset(view)
				expected_ndc := [2]f64{offset.x / 256.0, -offset.y / 256.0}
				proj_matrix := view_projection_matrix(view)
				clip := glam.d_mat4_mul_vec4(proj_matrix, {center.x, center.y, center_altitude, 1.0})
				testkit.expect_abs_diff_eq(t, clip.xy / clip.w, expected_ndc, epsilon = 1e-9)
				if oblique, ok := camera_projection.(Camera_Projection_Oblique); ok {
					// One logical pixel of height above the center altitude shifts
					// by `height_offset` screen pixels (x right, y down) from the
					// focal point.
					dh_meters := view_meters_per_pixel(view)
					lifted := glam.d_mat4_mul_vec4(proj_matrix, {center.x, center.y, center_altitude + dh_meters, 1.0})
					ndc_delta := lifted.xy / lifted.w - expected_ndc
					screen_delta := [2]f64{ndc_delta.x * 256.0, -ndc_delta.y * 256.0}
					testkit.expect_abs_diff_eq(t, screen_delta.x, oblique.height_offset.x, epsilon = 1e-9)
					testkit.expect_abs_diff_eq(t, screen_delta.y, oblique.height_offset.y, epsilon = 1e-9)
				}
			}
		}
	}
}

// The center's altitude is kept in meters: changes of the zoom and the
// center, including a move around an anchor, leave it as it was set, and
// the matrices still draw the center at that altitude at the center of
// the view.
@(test)
camera__transform_state__transform_state_test__the_center_altitude_holds_in_meters_through_zoom_and_center_changes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := pitched(60.0)
	defer transform_state_destroy(&state)
	transform_state_set_center_altitude(&state, 1200.0)
	draws_at_center :: proc(t: ^testing.T, state: ^Transform_State, loc := #caller_location) {
		view := &state.view
		location := view_center(view, .Unwrapped)
		center := mln_style.world_mapping_project(&mln_style.mercator, &location, view_scale(view))
		clip := glam.d_mat4_mul_vec4(view_projection_matrix(view), {center.x, center.y, 1200.0, 1.0})
		testkit.expect_abs_diff_eq(t, clip.xy / clip.w, [2]f64{}, epsilon = 1e-9, loc = loc)
	}
	draws_at_center(t, &state)

	center := unwrapped(0.0, -60.0)
	transform_state_set_lat_lng_zoom(&state, &center, 12.5)
	testing.expect_value(t, view_center_altitude(&state.view), 1200.0)
	draws_at_center(t, &state)

	center = unwrapped(61.0, 25.0)
	transform_state_set_lat_lng_zoom(&state, &center, 12.5)
	testing.expect_value(t, view_center_altitude(&state.view), 1200.0)
	draws_at_center(t, &state)

	lat_lng, err := view_screen_coordinate_to_lat_lng(&state.view, &Screen_Coordinate{100.0, 150.0}, .Unwrapped)
	testing.expect(t, err == nil)
	testing.expect(t, transform_state_move_lat_lng(&state, &lat_lng, &Screen_Coordinate{300.0, 350.0}) == nil)
	testing.expect(t, view_center(&state.view, .Unwrapped).lat != 61.0)
	testing.expect_value(t, view_center_altitude(&state.view), 1200.0)
	draws_at_center(t, &state)

	center = view_center_unwrapped(&state.view)
	transform_state_set_lat_lng_zoom(&state, &center, 4.0)
	testing.expect_value(t, view_center_altitude(&state.view), 1200.0)
	draws_at_center(t, &state)
}

// Where `view`'s projection matrix draws `lat_lng`, `height` meters above
// sea level, measured from the top edge (y down).
drawn_at :: proc(view: ^View, lat_lng: ^mln_style.Lat_Lng, height: f64) -> Screen_Coordinate {
	point := mln_style.world_mapping_project(&mln_style.mercator, lat_lng, view_scale(view))
	clip := glam.d_mat4_mul_vec4(view_projection_matrix(view), {point.x, point.y, height, 1.0})
	size := view_size(view)
	return {
		support.midpoint(clip.x / clip.w, 1.0) * f64(size.width),
		support.midpoint(-clip.y / clip.w, 1.0) * f64(size.height),
	}
}

// The line of sight through a point meets the plane at a height where the
// projection matrix draws the location it reads there, at that height; at
// sea level the location is `view_screen_coordinate_to_lat_lng`'s, to the bit.
@(test)
camera__transform_state__transform_state_test__a_point_reads_the_location_its_line_of_sight_meets_on_a_plane :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := pitched(55.0)
	defer transform_state_destroy(&state)
	center := unwrapped(30.0, 20.0)
	transform_state_set_lat_lng_zoom(&state, &center, 12.0)
	transform_state_set_center_altitude(&state, 400.0)
	view := &state.view
	point := Screen_Coordinate{140.0, 120.0}
	for height in ([?]f64{-300.0, 0.0, 400.0, 1500.0}) {
		location, err := view_screen_coordinate_to_lat_lng_at(view, &point, height, .Unwrapped)
		testing.expect(t, err == nil)
		drawn := drawn_at(view, &location, height)
		testing.expectf(t, support.hypot(drawn.x - point.x, drawn.y - point.y) < 1e-6, "%v m: %v", height, drawn)
	}
	at_sea_level, sea_level_err := view_screen_coordinate_to_lat_lng(view, &point, .Unwrapped)
	at_zero, zero_err := view_screen_coordinate_to_lat_lng_at(view, &point, 0.0, .Unwrapped)
	testing.expect(t, sea_level_err == nil && zero_err == nil)
	testing.expect_value(t, at_sea_level, at_zero)
}

// Moving a location on a plane above sea level to a point puts it there,
// at that height, with the zoom, the angles and the center's altitude
// kept; at sea level it is `transform_state_move_lat_lng`, to the bit.
@(test)
camera__transform_state__transform_state_test__moving_a_location_on_a_plane_puts_it_at_the_point :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := pitched(55.0)
	defer transform_state_destroy(&state)
	center := unwrapped(30.0, 20.0)
	transform_state_set_lat_lng_zoom(&state, &center, 12.0)
	transform_state_set_center_altitude(&state, 400.0)
	from, to := Screen_Coordinate{140.0, 392.0}, Screen_Coordinate{380.0, 312.0}
	for height in ([?]f64{0.0, 400.0, 1500.0}) {
		moved := transform_state_clone(&state)
		defer transform_state_destroy(&moved)
		location, err := view_screen_coordinate_to_lat_lng_at(&moved.view, &from, height, .Unwrapped)
		testing.expect(t, err == nil)
		testing.expect(t, transform_state_move_lat_lng_at(&moved, &location, &to, height) == nil)
		// The center's altitude in meters draws a little higher or lower at
		// the center's new latitude.
		landed := drawn_at(&moved.view, &location, height)
		testing.expectf(t, support.hypot(landed.x - to.x, landed.y - to.y) < 1e-2, "%v m: %v", height, landed)
		before, after := &state.view, &moved.view
		testing.expect_value(t, view_zoom(before), view_zoom(after))
		testing.expect_value(t, view_bearing_rad(before), view_bearing_rad(after))
		testing.expect_value(t, view_pitch(before), view_pitch(after))
		testing.expect_value(t, view_center_altitude(before), view_center_altitude(after))
		if height == 0.0 {
			flat := transform_state_clone(&state)
			defer transform_state_destroy(&flat)
			testing.expect(t, transform_state_move_lat_lng(&flat, &location, &to) == nil)
			testing.expect(t, transform_state_equal(&flat, &moved))
		}
	}
}

// The line of sight through the view's center descends through the center
// at its altitude, from the near plane to the far plane; through a point
// above the horizon of a steep view it rises.
@(test)
camera__transform_state__transform_state_test__the_line_of_sight_runs_from_the_near_plane_to_the_far_plane :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := pitched(60.0)
	defer transform_state_destroy(&state)
	transform_state_set_center_altitude(&state, 700.0)
	view := &state.view
	near, far, ok := view_line_of_sight(view, &Screen_Coordinate{256.0, 256.0})
	testing.expect(t, ok)
	testing.expectf(t, far.z < near.z && far.z < 700.0 && 700.0 < near.z, "%v %v", near, far)
	location := view_center(view, .Unwrapped)
	center := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &location)
	along := (700.0 - near.z) / (far.z - near.z)
	at := near + (far - near) * along
	testkit.expect_abs_diff_eq(t, at.xy, center, epsilon = 1e-12)

	steep := pitched(85.0)
	defer transform_state_destroy(&steep)
	near, far, ok = view_line_of_sight(&steep.view, &Screen_Coordinate{256.0, 12.0})
	testing.expect(t, ok)
	testing.expectf(t, far.z >= near.z, "%v %v", near, far)
}

@(test)
camera__transform_state__transform_state_test__terrain_near_and_far_planes_reach_the_lowest_ground__case_1_above_sea_level :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	terrain_near_and_far_planes_reach_the_lowest_ground(
		t,
		{500, 400},
		{46.5, 7.9},
		1200.0,
		12.25,
		900.0,
		8.0,
		1_952.317_066_220_289_5,
	)
}

@(test)
camera__transform_state__transform_state_test__terrain_near_and_far_planes_reach_the_lowest_ground__case_2_below_sea_level :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	terrain_near_and_far_planes_reach_the_lowest_ground(
		t,
		{500, 500},
		{0.0, 0.0},
		0.0,
		11.46,
		-455.5,
		10.0,
		1_870.617_879_146_915_8,
	)
}

// With terrain, the near plane stays close to the camera and the far plane
// reaches the lowest ground the view can show, with heights scaled on the
// WGS84 radius: over ground above sea level and below it.
terrain_near_and_far_planes_reach_the_lowest_ground :: proc(
	t: ^testing.T,
	size: mln_style.Size,
	center: [2]f64,
	center_altitude: f64,
	zoom: f64,
	min_elevation: f64,
	near_z: f64,
	expected_far_z: f64,
) {
	camera := CAMERA_DEFAULT
	camera.center = place(center[0], center[1])
	camera.center_altitude = center_altitude
	camera.zoom = zoom
	camera.bearing = 20.0
	camera.pitch = 60.0
	camera.fov = mln_style.rad2deg(DEFAULT_FOV)
	state := to_state(
		{
			camera = camera,
			extent = Logical_Extent{size = size, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_mercator(),
		},
	)
	defer transform_state_destroy(&state)
	transform_state_set_terrain_min_elevation(&state, min_elevation)
	view := &state.view
	testing.expect_value(t, view_near_z(view), near_z)
	far_z := view_far_z(view)
	testkit.expect_relative_eq(t, far_z, expected_far_z, max_relative = 1e-12)
	testing.expect_value(t, view_projection_matrix_with(view, view_near_z(view), false), view_projection_matrix(view))
}

@(test)
camera__transform_state__transform_state_test__a_flat_maps_far_plane_reaches_sea_level__case_1_street_at_high_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_flat_maps_far_plane_reaches_sea_level(t, {400, 600}, 40.7265, 18.5, 85.0, 48_092.474_873_440_81)
}

@(test)
camera__transform_state__transform_state_test__a_flat_maps_far_plane_reaches_sea_level__case_2_fill_extrusion :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_flat_maps_far_plane_reaches_sea_level(t, {512, 256}, 0.0, 18.0, 60.0, 1_600.688_938_664_939_8)
}

@(test)
camera__transform_state__transform_state_test__a_flat_maps_far_plane_reaches_sea_level__case_3_above_the_hundred_meter_floor :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_flat_maps_far_plane_reaches_sea_level(t, {512, 512}, 46.5, 15.0, 60.0, 1_835.278_585_207_511_7)
}

// Without terrain the far plane reaches the ground at sea level: from a
// camera less than 100 m up it reaches the plane 100 m below the camera,
// and from higher up, sea level, with heights scaled on the WGS84 radius.
a_flat_maps_far_plane_reaches_sea_level :: proc(
	t: ^testing.T,
	size: mln_style.Size,
	latitude: f64,
	zoom: f64,
	pitch: f64,
	expected: f64,
) {
	camera := CAMERA_DEFAULT
	camera.center = place(latitude, -73.99)
	camera.zoom = zoom
	camera.bearing = 20.0
	camera.pitch = pitch
	camera.fov = mln_style.rad2deg(DEFAULT_FOV)
	state := to_state(
		{
			camera = camera,
			extent = Logical_Extent{size = size, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_mercator(),
		},
	)
	defer transform_state_destroy(&state)
	far_z := view_far_z(&state.view)
	testkit.expect_relative_eq(t, far_z, expected, max_relative = 1e-12)
}

// A registered projection's far plane is Mercator's for a view of the same
// share of the world, however many meters its world is: centered on its
// world, it is Mercator's at the equator at the same zoom and pitch, for a
// camera above and below Mercator's 100 m.
@(test)
camera__transform_state__transform_state_test__a_registered_projections_far_plane_is_mercators_for_the_same_share_of_the_world :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Convert :: support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64)
	floor_plan := mapping(crs("test:floor-plan", Convert {
				call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
					return position * 100.0 / 180.0
				},
			}, Convert {
				call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
					return position * 180.0 / 100.0
				},
			}, {-50.0, 50.0}, 100.0))
	// Takes ownership of `projection`.
	state :: proc(projection: View_Projection, zoom, pitch: f64) -> Transform_State {
		camera := CAMERA_DEFAULT
		camera.center = place(0.0, 0.0)
		camera.zoom = zoom
		camera.pitch = pitch
		camera.fov = mln_style.rad2deg(DEFAULT_FOV)
		return to_state(
			{
				camera = camera,
				extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
				viewport = VIEWPORT_DEFAULT,
				projection = projection,
			},
		)
	}
	worlds := [?]mln_style.World_Mapping{identity(), floor_plan}
	defer for &world in worlds {
		mln_style.world_mapping_destroy(&world)
	}
	// Mercator's camera is hundreds of meters up at zoom 14, and a few at
	// zoom 21.
	zooms_and_pitches := [?][2]f64{{14.0, 60.0}, {14.0, 77.0}, {21.0, 85.0}}
	for &world in worlds {
		for zoom_and_pitch in zooms_and_pitches {
			zoom, pitch := zoom_and_pitch[0], zoom_and_pitch[1]
			mercator_state := state(view_projection_mercator(), zoom, pitch)
			defer transform_state_destroy(&mercator_state)
			registered_state := state(view_projection_planar(mln_style.world_mapping_clone(&world)), zoom, pitch)
			defer transform_state_destroy(&registered_state)
			mercator := view_far_z(&mercator_state.view)
			registered := view_far_z(&registered_state.view)
			testkit.expect_relative_eq(t, mercator, registered, max_relative = 1e-9)
		}
	}
}

// The camera's distance to sea level along its line of sight, at least half
// the distance to the center: for a center above, at and below sea level,
// and past the horizon's pitch.
@(test)
camera__transform_state__transform_state_test__the_camera_to_sea_level_distance_follows_the_line_of_sight :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	latitude, zoom := 46.5, 12.0
	// The pixels per meter: the world's pixels over the circumference at
	// the latitude, on the WGS84 radius that heights scale on.
	tau := 2.0 * f64(math.PI)
	pixels_per_meter := 512.0 * math.pow(2.0, zoom) / (tau * 6_378_137.0 * math.cos(mln_style.deg2rad(latitude)))
	pitches_and_altitudes := [?][2]f64{{60.0, 1200.0}, {60.0, 0.0}, {60.0, -400.0}, {60.0, -30_000.0}, {89.9, 1200.0}}
	for pitch_and_altitude in pitches_and_altitudes {
		pitch, altitude := pitch_and_altitude[0], pitch_and_altitude[1]
		state := pitched(pitch)
		defer transform_state_destroy(&state)
		center := unwrapped(latitude, 7.9)
		transform_state_set_lat_lng_zoom(&state, &center, zoom)
		transform_state_set_center_altitude(&state, altitude)
		view := &state.view
		camera_to_center := view_camera_to_center_distance(view)
		limited_pitch := mln_style.deg2rad(support.min_num(pitch, 89.25))
		expected := support.max_num(
			camera_to_center / 2.0,
			camera_to_center + altitude * pixels_per_meter / math.cos(limited_pitch),
		)
		distance := view_camera_to_sea_level_distance(view)
		testkit.expect_relative_eq(t, distance, expected, max_relative = 1e-12)
		if altitude == 0.0 {
			testing.expect_value(t, camera_to_center, distance)
		}
		if altitude == -30_000.0 {
			testing.expect(t, camera_to_center / 2.0 == distance, "at least half the distance to the center")
		}
	}
}

// With terrain, the far plane reaches ground 2 km below sea level up to
// the top of the view, where the flat map's plane cuts it off.
@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_sunken_ground :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := pitched(60.0)
	defer transform_state_destroy(&state)
	center := unwrapped(0.0, -60.0)
	transform_state_set_lat_lng_zoom(&state, &center, 13.0)
	// The depths of the sunken ground north of the center that shows. In temp
	// memory.
	depths :: proc(state: ^Transform_State) -> []f64 {
		view := &state.view
		proj_matrix := view_projection_matrix(view)
		shown := make([dynamic]f64, context.temp_allocator)
		for step in 0 ..< 8500 {
			lat_lng := place(f64(step) / 10_000.0, -60.0)
			point := mln_style.world_mapping_project(&mln_style.mercator, &lat_lng, view_scale(view))
			clip := glam.d_mat4_mul_vec4(proj_matrix, {point.x, point.y, -2000.0, 1.0})
			if clip.w > 0.0 && clip.y / clip.w <= 1.0 {
				append(&shown, clip.z / clip.w)
			}
		}
		return shown[:]
	}
	any_past := false
	for depth in depths(&state) {
		any_past ||= depth > 1.0
	}
	testing.expect(t, any_past)
	transform_state_set_terrain_min_elevation(&state, -2000.0)
	terrain := depths(&state)
	all_near := true
	for depth in terrain {
		all_near &&= depth < 1.0
	}
	testing.expect(t, len(terrain) != 0 && all_near)
}

// A rolled view reaches as far over terrain as its rotated corners do: in a
// portrait view rolled 90 degrees, the ground at the view's sides falls
// inside the depth range.
@(test)
camera__transform_state__transform_state_test__the_terrain_far_plane_reaches_a_rolled_views_sides :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	camera := CAMERA_DEFAULT
	camera.center = place(0.0, 0.0)
	camera.zoom = 12.0
	camera.pitch = 60.0
	camera.roll = 90.0
	camera.fov = 60.0
	state := to_state(
		{
			camera = camera,
			extent = Logical_Extent{size = {250, 500}, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_mercator(),
		},
	)
	defer transform_state_destroy(&state)
	transform_state_set_terrain_min_elevation(&state, 0.0)
	view := &state.view
	proj_matrix := view_projection_matrix(view)
	seen := 0
	for row in -150 ..= 150 {
		for column in -150 ..= 150 {
			lat_lng := place(f64(row) / 1000.0, f64(column) / 1000.0)
			point := mln_style.world_mapping_project(&mln_style.mercator, &lat_lng, view_scale(view))
			clip := glam.d_mat4_mul_vec4(proj_matrix, {point.x, point.y, 0.0, 1.0})
			if clip.w > 0.0 && abs(clip.x / clip.w) <= 1.0 && abs(clip.y / clip.w) <= 1.0 {
				seen += 1
				testing.expectf(t, clip.z / clip.w < 1.0, "%v is past the far plane", lat_lng)
			}
		}
	}
	testing.expectf(t, seen > 1000, "%v points in view", seen)
}

// A 512 by 512 view of latitude 52.5, longitude 13.4 at `zoom`, pitched
// 60 degrees and turned 20, its center `center_altitude` meters up, under
// `projection`, whose ownership it takes.
raised :: proc(projection: View_Projection, zoom, center_altitude: f64) -> Transform_State {
	camera := CAMERA_DEFAULT
	camera.center = place(52.5, 13.4)
	camera.center_altitude = center_altitude
	camera.zoom = zoom
	camera.pitch = 60.0
	camera.bearing = 20.0
	camera.fov = mln_style.rad2deg(DEFAULT_FOV)
	return to_state(
		{
			camera = camera,
			extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = projection,
		},
	)
}

homogeneous :: proc(v: [3]f64) -> [4]f64 {
	return {v.x, v.y, v.z, 1.0}
}

// The globe's camera looks at the center raised by its altitude: the
// center, as high as that, draws at the center of the view, and the eye is
// the camera's distance from it.
@(test)
camera__transform_state__transform_state_test__the_globe_draws_the_center_at_its_altitude_at_the_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	RADIUS :: f64(6_371_008.8)
	// The zoom and the center's altitude.
	centers := [?][2]f64{{3.0, 9000.0}, {8.0, -400.0}, {14.0, 3000.0}}
	for zoom_and_altitude in centers {
		zoom, center_altitude := zoom_and_altitude[0], zoom_and_altitude[1]
		state := raised(view_projection_vertical_perspective(), zoom, center_altitude)
		defer transform_state_destroy(&state)
		view := &state.view
		location := view_center(view, .Unwrapped)
		center := vertical_perspective_projection_surface_vector(&location) * (1.0 + center_altitude / RADIUS)
		clip := glam.d_mat4_mul_vec4(view_globe_view_projection_matrix(view), homogeneous(center))
		testkit.expect_abs_diff_eq(t, clip.xy / clip.w, [2]f64{}, epsilon = 1e-9)
		radius := view_globe_radius(view)
		distance := linalg.length(view_globe_camera_position(view) - center) * radius
		testkit.expect_abs_diff_eq(t, distance, view_camera_to_center_distance(view), epsilon = 1e-6)
	}
}

// On the globe, a location at a height converts to the screen and back,
// raised along its vertical, away from where it draws at sea level: within
// a hundredth of a pixel wherever the line of sight meets the sphere at
// that height, and at height 0 as the sea-level conversions, to the bit.
@(test)
camera__transform_state__transform_state_test__globe_conversions_at_a_height_undo_each_other :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := raised(view_projection_vertical_perspective(), 14.0, 1000.0)
	defer transform_state_destroy(&state)
	view := &state.view
	for row in 0 ..= 8 {
		for column in 0 ..= 8 {
			pixel := Screen_Coordinate{64.0 * f64(column), 30.0 * f64(row)}
			flat, flat_err := view_screen_coordinate_to_lat_lng(view, &pixel, .Unwrapped)
			testing.expect(t, flat_err == nil)
			at, at_err := view_screen_coordinate_to_lat_lng_at(view, &pixel, 0.0, .Unwrapped)
			testing.expect(t, at_err == nil)
			testing.expect_value(t, flat, at)
			testing.expect_value(
				t,
				view_lat_lng_to_screen_coordinate(view, &flat),
				view_lat_lng_to_screen_coordinate_at(view, &at, 0.0),
			)
			for height in ([?]f64{-300.0, 1000.0, 2500.0}) {
				location, err := view_screen_coordinate_to_lat_lng_at(view, &pixel, height, .Unwrapped)
				testing.expect(t, err == nil)
				back := view_lat_lng_to_screen_coordinate_at(view, &location, height)
				off := support.hypot(back.x - pixel.x, back.y - pixel.y)
				testing.expectf(t, off < 0.01, "%v m: %v comes back %v px off", height, pixel, off)
				// At sea level the location draws elsewhere, by its height.
				sea := view_lat_lng_to_screen_coordinate(view, &location)
				parallax := support.hypot(sea.x - pixel.x, sea.y - pixel.y)
				testing.expectf(
					t,
					parallax > 10.0,
					"%v m: %v is %v px from where it draws at sea level",
					height,
					pixel,
					parallax,
				)
			}
		}
	}
}

// On the globe, moving a location on the sphere at a height to a point
// puts it there at that height, with the zoom, the angles and the center's
// altitude kept.
@(test)
camera__transform_state__transform_state_test__moving_a_location_on_a_sphere_puts_it_at_the_point :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := raised(view_projection_vertical_perspective(), 14.0, 400.0)
	defer transform_state_destroy(&state)
	from, to := Screen_Coordinate{140.0, 392.0}, Screen_Coordinate{380.0, 312.0}
	for height in ([?]f64{0.0, 400.0, 1500.0}) {
		moved := transform_state_clone(&state)
		defer transform_state_destroy(&moved)
		location, err := view_screen_coordinate_to_lat_lng_at(&moved.view, &from, height, .Unwrapped)
		testing.expect(t, err == nil)
		testing.expect(t, transform_state_move_lat_lng_at(&moved, &location, &to, height) == nil)
		// Where the location, raised along its vertical, draws.
		lifted :=
			vertical_perspective_projection_surface_vector(&location) *
			(1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
		clip := glam.d_mat4_mul_vec4(view_globe_view_projection_matrix(&moved.view), homogeneous(lifted))
		landed := [2]f64{(clip.x / clip.w + 1.0) * 256.0, (1.0 - clip.y / clip.w) * 256.0}
		testing.expectf(t, support.hypot(landed.x - to.x, landed.y - to.y) < 1e-2, "%v m: %v", height, landed)
		before, after := &state.view, &moved.view
		testing.expect_value(t, view_bearing_rad(before), view_bearing_rad(after))
		testing.expect_value(t, view_pitch(before), view_pitch(after))
		testing.expect_value(t, view_center_altitude(before), view_center_altitude(after))
	}
}

// At zoom 12, where the `globe` preset hands over to Mercator, the globe
// draws the ground under a raised center where Mercator does, as it does
// under a center at sea level: the handover doesn't slide the map by the
// center's altitude.
@(test)
camera__transform_state__transform_state_test__the_globe_hands_over_to_mercator_with_the_center_raised :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	farthest_apart :: proc(t: ^testing.T, center_altitude: f64) -> f64 {
		mercator := raised(view_projection_mercator(), 12.0, center_altitude)
		defer transform_state_destroy(&mercator)
		globe := raised(view_projection_vertical_perspective(), 12.0, center_altitude)
		defer transform_state_destroy(&globe)
		farthest: f64 = 0.0
		for row in 0 ..= 8 {
			for column in 0 ..= 8 {
				// The ground that Mercator draws across the lower half of the
				// view, below its horizon.
				pixel := Screen_Coordinate{64.0 * f64(column), 256.0 + 32.0 * f64(row)}
				location, err := view_screen_coordinate_to_lat_lng(&mercator.view, &pixel, .Unwrapped)
				testing.expect(t, err == nil)
				drawn := view_lat_lng_to_screen_coordinate(&globe.view, &location)
				farthest = support.max_num(farthest, support.hypot(drawn.x - pixel.x, drawn.y - pixel.y))
			}
		}
		return farthest
	}
	at_sea_level := farthest_apart(t, 0.0)
	with_center_raised := farthest_apart(t, 3000.0)
	testing.expectf(t, at_sea_level < 2.0, "%v px apart at sea level", at_sea_level)
	testing.expectf(
		t,
		with_center_raised < at_sea_level + 1.0,
		"%v px apart with the center 3000 m up",
		with_center_raised,
	)
}

// Raising the eye and recentering

// The eye stands back from the center along the line of sight, and the
// middle point of the plane the renderer clips at is on that line, where
// the projection's clip z is 0, about twice the near plane's distance
// further. Raising the eye keeps the ground under it and the center it
// looks at, with its altitude, the bearing and the roll.
@(test)
camera__transform_state__transform_state_test__raising_the_eye_keeps_its_place_and_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := pitched(70.0)
	defer transform_state_destroy(&state)
	allow_any_pitch(&state)
	transform_state_set_bearing_rad(&state, -0.5)
	transform_state_set_roll(&state, 0.1)
	transform_state_set_center_altitude(&state, 1000.0)
	transform_state_set_terrain_min_elevation(&state, 800.0)
	view := view_clone(&state.view)
	defer view_destroy(&view)
	meters_per_pixel := view_meters_per_pixel(&view)
	world_size_ := world_size(view_scale(&view))
	eye := view_eye_position(&view)
	rise := math.cos(mln_style.deg2rad(70.0)) * view_camera_to_center_distance(&view) * meters_per_pixel
	testkit.expect_abs_diff_eq(t, eye.z, 1000.0 + rise, epsilon = 1e-6)
	middle := view_near_plane_points(&view)[4]
	to_middle := [3]f64 {
		(middle.x - eye.x) * world_size_,
		(middle.y - eye.y) * world_size_,
		(middle.z - eye.z) / meters_per_pixel,
	}
	near, far := view_near_z(&view), view_far_z(&view)
	testkit.expect_abs_diff_eq(t, linalg.length(to_middle), 2.0 * near * far / (far + near), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(
		t,
		to_middle.z / linalg.length(to_middle),
		-math.cos(mln_style.deg2rad(70.0)),
		epsilon = 1e-9,
	)

	testing.expect(t, transform_state_raise_eye(&state, 500.0))
	raised_ := &state.view
	center_before, center_after := view_center(&view, .Unwrapped), view_center(raised_, .Unwrapped)
	testkit.expect_abs_diff_eq(t, center_after.lat, center_before.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, center_after.lon, center_before.lon, epsilon = 1e-9)
	testing.expect_value(t, view_center_altitude(raised_), 1000.0)
	testing.expect_value(t, view_bearing_rad(raised_), -0.5)
	testing.expect_value(t, view_roll(raised_), 0.1)
	testing.expect(t, view_pitch(raised_) < view_pitch(&view) && view_zoom(raised_) < view_zoom(&view))
	raised_eye := view_eye_position(raised_)
	testing.expectf(t, linalg.length(raised_eye.xy - eye.xy) * world_size_ < 1e-6, "%v %v", raised_eye, eye)
	testkit.expect_abs_diff_eq(t, raised_eye.z, eye.z + 500.0, epsilon = 1e-6)
}

// An eye below sea level raised to it looks level at a center at sea
// level, from as far as it stood across the ground: pitch 90 and the zoom
// that keeps that distance.
@(test)
camera__transform_state__transform_state_test__an_eye_raised_level_with_the_center_looks_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := pitched(95.0)
	defer transform_state_destroy(&state)
	allow_any_pitch(&state)
	transform_state_set_pitch(&state, mln_style.deg2rad(95.0))
	eye := view_eye_position(&state.view)
	testing.expectf(t, eye.z < 0.0, "%v", eye)
	testing.expect(t, transform_state_raise_eye(&state, -eye.z))
	testkit.expect_abs_diff_eq(t, view_pitch(&state.view), mln_style.deg2rad(90.0), epsilon = 1e-12)
	zoom := 5.0 + support.log2(f64(1.0 / math.sin(mln_style.deg2rad(95.0))))
	testkit.expect_abs_diff_eq(t, view_zoom(&state.view), zoom, epsilon = 1e-12)
}

// A view at latitude 45, zoom 14 and pitch 60, turned, with the center at
// sea level, and the point 1000 m up on its center's line of sight, where
// ground that rises in front of the center would meet it.
looking_at_a_rise :: proc() -> (state: Transform_State, hit: Ground_Hit) {
	state = pitched(60.0)
	transform_state_set_bearing_rad(&state, -0.5)
	lat_lng := unwrapped(45.0, 10.0)
	transform_state_set_lat_lng_zoom(&state, &lat_lng, 14.0)
	view := &state.view
	location := view_center(view, .Unwrapped)
	center := view_lat_lng_to_screen_coordinate(view, &location)
	near, far, ok := view_line_of_sight(view, &center)
	fmt.assertf(ok, "no line of sight through %v", center)
	point := near + (far - near) * ((1000.0 - near.z) / (far.z - near.z))
	return state, Ground_Hit{world = point.xy, height = 1000.0}
}

// Meters along the ground at latitude 45 in a unit of Web Mercator at zoom 0.
meters_at_45 :: proc() -> f64 {
	lat_lng := place(45.0, 0.0)
	return mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &lat_lng)
}

// Moving the center along the view onto a point of its line of sight keeps
// the eye, the pitch and the bearing, and zooms in to the nearer center,
// which stands where the view at the new latitude reaches the point's
// height, off it by far less than a meter.
@(test)
camera__transform_state__transform_state_test__recentering_keeps_the_eye_and_moves_the_center_along_the_view :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state, hit := looking_at_a_rise()
	defer transform_state_destroy(&state)
	before := view_clone(&state.view)
	defer view_destroy(&before)
	testing.expect(t, transform_state_recenter_on(&state, &hit))
	view := &state.view
	testing.expect_value(t, view_pitch(&before), view_pitch(view))
	testing.expect_value(t, view_bearing_rad(&before), view_bearing_rad(view))
	moved := view_eye_position(view) - view_eye_position(&before)
	moved = {moved.x * meters_at_45(), moved.y * meters_at_45(), moved.z}
	testing.expectf(t, linalg.length(moved) < 1e-5, "the eye moved %v m", moved)
	testing.expectf(t, view_zoom(view) > view_zoom(&before) + 0.1, "%v", view_zoom(view))
	location := view_center(view, .Unwrapped)
	center := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &location)
	off := [3]f64 {
		(center.x - hit.world.x) * meters_at_45(),
		(center.y - hit.world.y) * meters_at_45(),
		view_center_altitude(view) - hit.height,
	}
	testing.expectf(
		t,
		linalg.length(off) > 1e-3 && linalg.length(off) < 1.0,
		"the center stands %v m off the point",
		off,
	)
}

// A point behind the eye, or a zoom past the limit, leaves the state as it
// is.
@(test)
camera__transform_state__transform_state_test__recentering_refuses_a_point_behind_the_eye_or_past_the_zoom_limit :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state, hit := looking_at_a_rise()
	defer transform_state_destroy(&state)
	before := transform_state_clone(&state)
	defer transform_state_destroy(&before)
	eye := view_eye_position(&state.view)
	behind := Ground_Hit {
		world  = hit.world + (eye.xy - hit.world) * 2.0,
		height = hit.height,
	}
	testing.expect(t, !transform_state_recenter_on(&state, &behind))
	testing.expect(t, transform_state_equal(&before, &state))
	limits := state.limits
	limits.max_zoom = 14.0
	set_limits(&state, limits)
	limited := transform_state_clone(&state)
	defer transform_state_destroy(&limited)
	testing.expect(t, !transform_state_recenter_on(&state, &hit))
	testing.expect(t, transform_state_equal(&limited, &state))
}

// A center the bounds would move leaves the state as it is: bounds that
// hold the center but not the point.
@(test)
camera__transform_state__transform_state_test__recentering_refuses_a_center_out_of_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	state, hit := looking_at_a_rise()
	defer transform_state_destroy(&state)
	center := view_center(&state.view, .Unwrapped)
	corner :: proc(center: mln_style.Lat_Lng, offset: f64) -> mln_style.Lat_Lng {
		return place(center.lat + offset, center.lon + offset)
	}
	limits := state.limits
	limits.bounds = mln_style.lat_lng_bounds_hull(corner(center, -1e-3), corner(center, 1e-3))
	set_limits(&state, limits)
	before := transform_state_clone(&state)
	defer transform_state_destroy(&before)
	testing.expect(t, !transform_state_recenter_on(&state, &hit))
	testing.expect(t, transform_state_equal(&before, &state))
}

// Raising the eye and recentering on the globe

// The globe's radius in meters, which heights on it are measured against.
GLOBE_RADIUS :: VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS

// A 512 by 512 view under `vertical-perspective` of latitude 46.5,
// longitude 7.9 at zoom 14, at `pitch` degrees and `bearing`, the center
// `center_altitude` meters up.
on_globe :: proc(pitch, bearing, center_altitude: f64) -> Transform_State {
	camera := CAMERA_DEFAULT
	camera.center = place(46.5, 7.9)
	camera.center_altitude = center_altitude
	camera.zoom = 14.0
	camera.pitch = pitch
	camera.bearing = bearing
	camera.fov = mln_style.rad2deg(DEFAULT_FOV)
	state := to_state(
		{
			camera = camera,
			extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_vertical_perspective(),
		},
	)
	allow_any_pitch(&state)
	fmt.assertf(view_is_globe(&state.view), "the view is flat")
	return state
}

// The unit-sphere point of a point of `view_eye_position`'s
// units: a Web Mercator point at zoom 0 and a height.
on_sphere :: proc(point: [3]f64) -> [3]f64 {
	world := point.xy
	location, err := mln_style.world_mapping_lat_lng_from_world(&mln_style.mercator, &world)
	fmt.assertf(err == nil, "%v has no location", point)
	return vertical_perspective_projection_surface_vector(&location) * (1.0 + point.z / GLOBE_RADIUS)
}

// On the globe the eye stands where the camera is, back from the center
// at its altitude along the view, and its height is measured from the
// sea-level sphere; the points of the plane the renderer clips at are the
// same distance from the eye along the view, past the near plane's and
// short of twice it.
@(test)
camera__transform_state__transform_state_test__the_globe_eye_and_near_plane_are_the_cameras :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := on_globe(70.0, 0.0, 1500.0)
	defer transform_state_destroy(&state)
	transform_state_set_terrain_min_elevation(&state, 1000.0)
	view := &state.view
	radius := view_globe_radius(view)
	eye_distance := view_camera_to_center_distance(view) / radius
	pitch := mln_style.deg2rad(70.0)
	// Looking north, the eye is south of the center, on its meridian.
	south, up := math.sin(pitch) * eye_distance, 1.0 + 1500.0 / GLOBE_RADIUS + math.cos(pitch) * eye_distance
	center := view_center(view, .Unwrapped)
	under := place(center.lat - mln_style.rad2deg(support.atan2(f64(south), f64(up))), center.lon)
	expected := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &under)
	eye_world := view_eye_position(view)
	testkit.expect_abs_diff_eq(t, eye_world.xy, expected, epsilon = 1e-12)
	height := (support.hypot(south, up) - 1.0) * GLOBE_RADIUS
	testkit.expect_abs_diff_eq(t, eye_world.z, height, epsilon = 1e-6)

	eye := on_sphere(eye_world)
	raised_center := vertical_perspective_projection_surface_vector(&center) * (1.0 + 1500.0 / GLOBE_RADIUS)
	forward := glam.d_vec3_normalize(raised_center - eye)
	points := view_near_plane_points(view)
	middle := on_sphere(points[4]) - eye
	distance := linalg.length(middle) * radius
	testing.expectf(t, view_near_z(view) < distance && distance < 2.0 * view_near_z(view), "%v", distance)
	testing.expectf(t, linalg.length(middle - forward * distance / radius) * radius < 1e-3, "%v", middle)
	for point in points {
		along := linalg.dot(on_sphere(point) - eye, forward) * radius
		testkit.expect_abs_diff_eq(t, along, distance, epsilon = 1e-3)
	}
}

// On the globe at zoom 14, raising the eye over a ridge 300 m above it
// clears the ridge, keeping the center, its altitude and the bearing, and
// the ground under the eye.
@(test)
camera__transform_state__transform_state_test__raising_the_eye_on_the_globe_clears_a_ridge :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := on_globe(70.0, 40.0, 1000.0)
	defer transform_state_destroy(&state)
	transform_state_set_terrain_min_elevation(&state, 800.0)
	before := view_clone(&state.view)
	defer view_destroy(&before)
	eye := view_eye_position(&before)
	ridge := eye.z + 300.0
	testing.expect(t, transform_state_raise_eye(&state, ridge - eye.z))
	raised_ := &state.view
	raised_eye := view_eye_position(raised_)
	testkit.expect_abs_diff_eq(t, raised_eye.z, ridge, epsilon = 0.01)
	center_before, center_after := view_center(&before, .Unwrapped), view_center(raised_, .Unwrapped)
	testkit.expect_abs_diff_eq(t, center_after.lat, center_before.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, center_after.lon, center_before.lon, epsilon = 1e-9)
	testing.expect_value(t, view_center_altitude(raised_), 1000.0)
	testing.expect_value(t, view_bearing_rad(raised_), view_bearing_rad(&before))
	under :: proc(eye: [3]f64) -> [3]f64 {
		return on_sphere({eye.x, eye.y, 0.0})
	}
	moved := linalg.length(under(raised_eye) - under(eye)) * GLOBE_RADIUS
	testing.expectf(t, moved < 0.5, "the ground under the eye moved %v m", moved)
}

// Vertical perspective below zoom 14.1, and Mercator from it.
globe_below_14_1 :: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
	return view_projection_vertical_perspective() if zoom < 14.1 else view_projection_mercator()
}

@(test)
camera__transform_state__transform_state_test__recentering_can_leave_the_globe_across_the_antimeridian :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := pitched(0.0)
	defer transform_state_destroy(&state)
	lat_lng := unwrapped(0.0, 210.0)
	transform_state_set_lat_lng_zoom(&state, &lat_lng, 14.0)
	transform_state_set_projection_resolver(&state, by_zoom(globe_below_14_1), AXIS_REGIMES_RESTING)
	testing.expect(t, view_is_globe(&state.view))
	testkit.expect_abs_diff_eq(t, view_center_unwrapped(&state.view).lon, 210.0, epsilon = 1e-9)
	location := place(0.0, -150.0)
	world := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &location)
	hit := Ground_Hit {
		world  = world,
		height = 1000.0,
	}
	testing.expect(t, transform_state_recenter_on(&state, &hit))
	testing.expect(t, !view_is_globe(&state.view))
	testkit.expect_abs_diff_eq(t, view_center_unwrapped(&state.view).lon, 210.0, epsilon = 1e-9)
}

@(test)
camera__transform_state__transform_state_test__recentering_refuses_a_projection_change_that_would_lock_the_bearing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := on_globe(0.0, 30.0, 0.0)
	defer transform_state_destroy(&state)
	limits := state.limits
	limits.bearing = Bearing_Limit_Locked_Below {
		min_zoom = 14.5,
		bearing  = 0.0,
	}
	set_limits(&state, limits)
	transform_state_set_projection_resolver(&state, by_zoom(globe_below_14_1), AXIS_REGIMES_RESTING)
	before := transform_state_clone(&state)
	defer transform_state_destroy(&before)
	location := mln_style.Lat_Lng(view_center_unwrapped(&state.view))
	world := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &location)
	hit := Ground_Hit {
		world  = world,
		height = 300.0,
	}
	testing.expect(t, !transform_state_recenter_on(&state, &hit))
	testing.expect(t, transform_state_equal(&state, &before))
}

// On the globe at zoom 14, moving the center along the view onto a point
// 1000 m up on its line of sight puts the center there, keeps the pitch
// and the bearing, and moves the eye less than a meter.
@(test)
camera__transform_state__transform_state_test__recentering_on_the_globe_keeps_the_eye :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := on_globe(60.0, 30.0, 0.0)
	defer transform_state_destroy(&state)
	before := view_clone(&state.view)
	defer view_destroy(&before)
	eye := view_globe_camera_position(&before)
	center_location := view_center(&before, .Unwrapped)
	center := vertical_perspective_projection_surface_vector(&center_location)
	forward := glam.d_vec3_normalize(center - eye)
	// Where the center's line of sight comes down to 1000 m.
	radius := 1.0 + 1000.0 / GLOBE_RADIUS
	b := linalg.dot(eye, forward)
	distance := -b - math.sqrt(b * b - linalg.length2(eye) + radius * radius)
	point := eye + forward * distance
	location, ok := vertical_perspective_projection_surface_vector_to_lat_lng(glam.d_vec3_normalize(point))
	testing.expect(t, ok)
	world := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &location)
	hit := Ground_Hit {
		world  = world,
		height = 1000.0,
	}

	testing.expect(t, transform_state_recenter_on(&state, &hit))
	view := &state.view
	testing.expect_value(t, view_pitch(&before), view_pitch(view))
	testing.expect_value(t, view_bearing_rad(&before), view_bearing_rad(view))
	moved := linalg.length(view_globe_camera_position(view) - eye) * GLOBE_RADIUS
	testing.expectf(t, moved < 1.0, "the eye moved %v m", moved)
	testkit.expect_abs_diff_eq(t, view_center_altitude(view), 1000.0, epsilon = 0.01)
	landed := view_center(view, .Unwrapped)
	off :=
		linalg.length(vertical_perspective_projection_surface_vector(&landed) - glam.d_vec3_normalize(point)) *
		GLOBE_RADIUS
	testing.expectf(t, off < 0.01, "the center %v m from the point", off)
	testing.expectf(t, view_zoom(view) > view_zoom(&before) + 0.1, "%v", view_zoom(view))
}

// A `width` by `height` view of the equator at zoom 12, `pitch` and `roll`
// degrees, with a field of view of 60 degrees, `padding`, and terrain down
// to sea level.
rolled :: proc(width, height: u32, pitch, roll: f64, padding: Edge_Insets) -> Transform_State {
	camera := CAMERA_DEFAULT
	camera.center = place(0.0, 0.0)
	camera.zoom = 12.0
	camera.pitch = pitch
	camera.roll = roll
	camera.fov = 60.0
	viewport := VIEWPORT_DEFAULT
	viewport.padding = padding
	state := to_state(
		{
			camera = camera,
			extent = Logical_Extent{size = {width, height}, scale_factor = 1.0},
			viewport = viewport,
			projection = view_projection_mercator(),
		},
	)
	transform_state_set_terrain_min_elevation(&state, 0.0)
	return state
}

// A point of the ground in view: its depth from the camera in pixels and its
// clip z over w.
Visible_Point :: struct {
	depth: f64,
	z:     f64,
}

// The sea-level ground within a degree of the equator's center that
// `state` shows below the flat map's horizon: each point's depth from the camera
// in pixels and its clip z over w. In temp memory.
visible_sea_level :: proc(state: ^Transform_State) -> []Visible_Point {
	view := &state.view
	proj_matrix := view_projection_matrix(view)
	// How far the ground at the flat map's horizon is from the camera along its
	// line of sight: the far plane need not reach past it.
	pitch := view_pitch(view)
	camera_height := view_camera_to_center_distance(view) * math.cos(pitch)
	horizon_angle := pitch + support.atan(f64(view_mercator_horizon(view) / view_camera_to_center_distance(view)))
	horizon_depth := camera_height * math.cos(horizon_angle - pitch) / math.cos(horizon_angle)
	ground := make([dynamic]Visible_Point, context.temp_allocator)
	for row in -250 ..= 250 {
		for column in -250 ..= 250 {
			lat_lng := place(f64(row) / 250.0, f64(column) / 250.0)
			point := mln_style.world_mapping_project(&mln_style.mercator, &lat_lng, view_scale(view))
			clip := glam.d_mat4_mul_vec4(proj_matrix, {point.x, point.y, 0.0, 1.0})
			in_view := clip.w > 0.0 && abs(clip.x / clip.w) <= 1.0 && abs(clip.y / clip.w) <= 1.0
			if in_view && clip.w < horizon_depth * 0.999 {
				append(&ground, Visible_Point{clip.w, clip.z / clip.w})
			}
		}
	}
	return ground[:]
}

// Takes ownership of `state`.
assert_ground_within_far_plane :: proc(t: ^testing.T, state: Transform_State, elevations: [2]Maybe(f64)) {
	state := state
	defer transform_state_destroy(&state)
	for min_elevation in elevations {
		transform_state_set_terrain_min_elevation(&state, min_elevation)
		ground := visible_sea_level(&state)
		testing.expectf(t, len(ground) > 1000, "%v points in view", len(ground))
		farthest := Visible_Point{0.0, 0.0}
		for point in ground {
			if point.depth > farthest.depth {
				farthest = point
			}
		}
		far := view_far_z(&state.view)
		testing.expectf(
			t,
			farthest.z < 1.0,
			"%v: ground %v px away is past the far plane at %v",
			min_elevation,
			farthest.depth,
			far,
		)
	}
}

BOTTOM_PADDING :: Edge_Insets {
	bottom = 50.0,
}
LEFT_PADDING :: Edge_Insets {
	left = 200.0,
}
RIGHT_PADDING :: Edge_Insets {
	right = 200.0,
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_1_quarter_turn_bottom_padding :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, 90.0, BOTTOM_PADDING, .Upwards)
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_2_quarter_turn_left_padding :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, 90.0, LEFT_PADDING, .Upwards)
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_3_negative_quarter_turn :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, -90.0, RIGHT_PADDING, .Upwards)
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_4_half_turn :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, 180.0, BOTTOM_PADDING, .Upwards)
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_5_north_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, 0.0, BOTTOM_PADDING, .Upwards)
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_6_north_right :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, 0.0, BOTTOM_PADDING, .Rightwards)
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_7_north_left :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, 0.0, LEFT_PADDING, .Leftwards)
}

@(test)
camera__transform_state__transform_state_test__the_far_plane_reaches_a_turned_views_farthest_corner__case_8_north_down_with_roll :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_far_plane_reaches_a_turned_views_farthest_corner(t, 30.0, RIGHT_PADDING, .Downwards)
}

// Roll and north orientation turn the view, and padding moves its center off either axis.
the_far_plane_reaches_a_turned_views_farthest_corner :: proc(
	t: ^testing.T,
	roll: f64,
	padding: Edge_Insets,
	orientation: North_Orientation,
) {
	state := rolled(1000, 500, 30.0, roll, padding)
	transform_state_set_north_orientation(&state, orientation)
	assert_ground_within_far_plane(t, state, {0.0, nil})
}

@(test)
camera__transform_state__transform_state_test__padding_far_up_the_map_keeps_the_far_plane :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := rolled(2000, 500, 30.0, 90.0, Edge_Insets{top = 0.0, left = 1000.0, bottom = 0.0, right = 0.0})
	assert_ground_within_far_plane(t, state, {nil, 0.0})
}

@(test)
camera__transform_state__transform_state_test__far_plane_extends_for_negative_content_elevation_preserving_near_and_terrain_fog :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for pitch in ([?]f64{0.0, 60.0}) {
		camera := CAMERA_DEFAULT
		camera.zoom = 16.0
		camera.pitch = pitch
		camera.fov = mln_style.rad2deg(DEFAULT_FOV)
		state := to_state(
			{
				camera = camera,
				extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
				viewport = VIEWPORT_DEFAULT,
				projection = view_projection_mercator(),
			},
		)
		defer transform_state_destroy(&state)
		base := &state.view
		extended := view_with_min_content_elevation(base, -30.0)
		defer view_destroy(&extended)
		testing.expect_value(t, view_near_z(&extended), view_near_z(base))
		testing.expect_value(t, view_ground_far_z(&extended), view_far_z(base))
		testing.expectf(t, view_far_z(&extended) > view_far_z(base), "pitch %v: far_z should grow for -30 m", pitch)
	}
}

// Golden tests

// Each `_match_rust` test runs pseudo-random states and operations and
// compares, per operation, the hash of the bits of every state and answer after
// it with the one that the oracle printed for them.

// The generator of the operations that the oracle draws too.
Rng :: distinct u64

rng_next :: proc(r: ^Rng) -> u64 {
	r^ ~= r^ << 13
	r^ ~= r^ >> 7
	r^ ~= r^ << 17
	return u64(r^)
}

rng_below :: proc(r: ^Rng, n: u64) -> int {
	return int((rng_next(r) >> 20) % n)
}

rng_f64 :: proc(r: ^Rng, lo, hi: f64) -> f64 {
	unit := f64(rng_next(r) >> 11) / f64(u64(1) << 53)
	return lo + unit * (hi - lo)
}

// FNV-1a of an operation's results.
Hash :: distinct u64

HASH_START :: Hash(0xcbf29ce484222325)

hash_u64 :: proc(h: ^Hash, value: u64) {
	for i in uint(0) ..< 8 {
		h^ = (h^ ~ Hash(value >> (8 * i) & 0xff)) * 0x100000001b3
	}
}

// Every NaN hashes alike.
hash_f64s :: proc(h: ^Hash, values: ..f64) {
	for value in values {
		hash_u64(h, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

hash_bool :: proc(h: ^Hash, value: bool) {
	hash_u64(h, u64(value))
}

hash_text :: proc(h: ^Hash, value: string) {
	for i in 0 ..< len(value) {
		hash_u64(h, u64(value[i]))
	}
}

hash_lat_lng :: proc(h: ^Hash, l: mln_style.Lat_Lng) {
	hash_f64s(h, l.lat, l.lon)
}

hash_pose :: proc(h: ^Hash, p: ^Pose) {
	hash_f64s(h, p.focus.x, p.focus.y, p.center_point.x, p.center_point.y, p.center_altitude)
	hash_f64s(h, p.scale, p.bearing, p.pitch, p.roll, p.fov)
}

hash_projection :: proc(h: ^Hash, p: ^View_Projection) {
	hash_f64s(h, p.transition)
	hash_text(h, mln_style.map_projection_name(&p.from))
	hash_text(h, mln_style.map_projection_name(&p.to))
}

hash_resolved :: proc(h: ^Hash, r: ^Resolved_Pose) {
	hash_pose(h, &r.pose)
	hash_projection(h, &r.projection)
	hash_lat_lng(h, resolved_pose_center(r))
	hash_f64s(h, f64(resolved_pose_zoom(r)), f64(resolved_pose_ground_zoom(r)))
}

hash_state :: proc(h: ^Hash, s: ^Transform_State) {
	params := view_params(&s.view)
	hash_u64(h, s.revision)
	hash_pose(h, &params.pose)
	hash_projection(h, &params.projection)
	hash_u64(h, u64(params.size.width))
	hash_u64(h, u64(params.size.height))
	hash_f64s(h, params.padding.top, params.padding.left, params.padding.bottom, params.padding.right)
	hash_f64s(h, params.terrain_min_elevation.? or_else -1.0)
	trial, tries := transform_state_terrain_trial(s)
	hash_bool(h, tries)
	if tries {
		transform_state_destroy(&trial)
	}
}

random_insets :: proc(r: ^Rng) -> Edge_Insets {
	if rng_below(r, 2) == 0 {
		return {}
	}
	top := rng_f64(r, 0.0, 100.0)
	left := rng_f64(r, 0.0, 100.0)
	bottom := rng_f64(r, 0.0, 100.0)
	right := rng_f64(r, 0.0, 100.0)
	return {top = top, left = left, bottom = bottom, right = right}
}

random_place :: proc(r: ^Rng) -> mln_style.Lat_Lng {
	lat := rng_f64(r, -90.0, 90.0) if rng_below(r, 3) == 0 else rng_f64(r, -70.0, 70.0)
	lon := rng_f64(r, -500.0, 500.0) if rng_below(r, 3) == 0 else rng_f64(r, -180.0, 180.0)
	return mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
}

random_regime :: proc(r: ^Rng) -> Regime {
	switch rng_below(r, 6) {
	case 0:
		return .Elastic
	case 1:
		return .Physical_Only
	}
	return .Resting
}

random_regimes :: proc(r: ^Rng) -> Axis_Regimes {
	switch rng_below(r, 4) {
	case 0:
		pan := random_regime(r)
		zoom := random_regime(r)
		pitch := random_regime(r)
		bearing := random_regime(r)
		return {pan, zoom, pitch, bearing}
	case 1:
		return AXIS_REGIMES_POSITION
	}
	return AXIS_REGIMES_RESTING
}

random_latch :: proc(r: ^Rng, s: ^Transform_State) -> Maybe(Bearing_Latch) {
	if rng_below(r, 3) == 0 {
		return bearing_latch_from_state(s)
	}
	return nil
}

random_limits :: proc(r: ^Rng) -> Camera_Limits {
	limits: Camera_Limits
	switch rng_below(r, 3) {
	case 0:
		limits = camera_limits_default()
	case 1:
		limits = camera_limits_fixed()
	case:
		limits = camera_limits_widest()
	}
	if rng_below(r, 2) == 0 {
		lat := rng_f64(r, -80.0, 70.0)
		lon := rng_f64(r, -200.0, 170.0)
		high := rng_f64(r, 1.0, 60.0)
		wide := rng_f64(r, 1.0, 200.0)
		sw := mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		ne := mln_style.lat_lng_saturating(lat + high, lon + wide, .Unwrapped)
		limits.bounds = mln_style.lat_lng_bounds_hull(sw, ne)
	}
	switch rng_below(r, 6) {
	case 0:
		limits.constrain_mode = .None
	case 1:
		limits.constrain_mode = .Height_Only
	case 2:
		limits.constrain_mode = .Width_And_Height
	case:
		limits.constrain_mode = .Screen
	}
	if rng_below(r, 3) == 0 {
		limits.min_zoom = rng_f64(r, 0.0, 7.0)
		limits.max_zoom = limits.min_zoom + rng_f64(r, 0.0, 16.0)
	}
	if rng_below(r, 4) == 0 {
		limits.max_pitch = rng_f64(r, 0.0, 120.0)
	}
	return limits
}

globe_to_mercator :: proc(transition: f64) -> View_Projection {
	projection, err := view_projection_between(
		mln_style.map_projection_vertical_perspective(),
		mln_style.map_projection_mercator(),
		transition,
	)
	assert(err == nil)
	return projection
}

// What a state draws in, by the zoom: `kind` as the oracle's `states` count
// them. The caller's to destroy.
make_resolver :: proc(kind: int, transition: f64, identity: ^mln_style.Map_Projection) -> Projection_Resolver {
	resolver: Projection_Resolver
	switch kind {
	case 0:
		resolver = view_projection_mercator()
	case 1:
		resolver = view_projection_vertical_perspective()
	case 2:
		resolver = globe_to_mercator(transition)
	case 3:
		resolver = view_projection_single(mln_style.map_projection_clone(identity))
	case 4:
		resolver = Projection_Resolver_By_Zoom(
			support.arc_closure_from_proc(proc(_: rawptr, zoom: f64, _: runtime.Allocator) -> View_Projection {
					if zoom < 5.0 {
						return view_projection_vertical_perspective()
					} else if zoom < 6.0 {
						return globe_to_mercator(zoom - 5.0)
					}
					return view_projection_mercator()
				}),
		)
	case 5:
		resolver = Projection_Resolver_By_Zoom(
			support.arc_closure_create(
				mln_style.map_projection_clone(identity),
				proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
					if zoom < 4.0 {
						return view_projection_mercator()
					}
					identity := mln_style.map_projection_clone((^mln_style.Map_Projection)(env), allocator)
					return view_projection_single(identity, allocator)
				},
				mln_style.map_projection_destroy,
			),
		)
	case:
		resolver = Projection_Resolver_By_Zoom(
			support.arc_closure_from_proc(proc(_: rawptr, zoom: f64, _: runtime.Allocator) -> View_Projection {
					if zoom < 3.0 {
						return view_projection_mercator()
					}
					return view_projection_vertical_perspective()
				}),
		)
	}
	return resolver
}

// The operations that are hashed apart, as the oracle numbers and prints them.
Operation :: enum {
	Start,
	Size,
	Resolver,
	Limits,
	Deferred,
	Free_Camera,
	Lat_Lng_Zoom,
	Altitude,
	Raise,
	Restore,
	Trial,
	Recenter,
	Hold,
	Commit,
	Plan,
	Angles,
	Viewport,
	Rebase,
	Terrain,
	Apparent,
	Answers,
	Equal,
}

step :: proc(
	s: ^Transform_State,
	op: Operation,
	r: ^Rng,
	h: ^Hash,
	fixed: Maybe(int),
	identity: ^mln_style.Map_Projection,
) {
	size := view_size(&s.view)
	view := &s.view
	switch op {
	case .Start:
	case .Size:
		width := u32(1 + rng_below(r, 2000))
		height := u32(1 + rng_below(r, 1500))
		transform_state_set_size(s, {0, height} if rng_below(r, 20) == 0 else {width, height})
	case .Resolver:
		kind := fixed.? or_else rng_below(r, 7)
		transition := rng_f64(r, 0.0, 1.0)
		regimes := random_regimes(r)
		resolver := make_resolver(kind, transition, identity)
		if kind < 3 {
			b := strings.builder_make(context.temp_allocator)
			projection_resolver_debug_format(&b, &resolver)
			hash_text(h, strings.to_string(b))
		}
		hash_f64s(h, transform_state_set_projection_resolver(s, resolver, regimes))
	case .Limits:
		limits := random_limits(r)
		changed, err := transform_state_apply_limits(s, &limits)
		hash_bool(h, err == nil && changed)
	case .Deferred:
		limits := random_limits(r)
		changed, constrained, err := transform_state_set_limits_deferred(s, &limits)
		hash_bool(h, err == nil)
		if err == nil {
			hash_bool(h, changed)
			hash_bool(h, constrained)
		}
	case .Free_Camera:
		options: Free_Camera_Options
		if rng_below(r, 3) != 0 {
			x := rng_f64(r, -0.5, 1.5)
			y := rng_f64(r, 0.0, 1.0)
			z := rng_f64(r, -7.0, 1.0)
			options.position = [3]f64{x, y, z if rng_below(r, 10) == 0 else math.exp(z)}
		}
		if rng_below(r, 3) != 0 {
			x := rng_f64(r, -1.0, 1.0)
			y := rng_f64(r, -1.0, 1.0)
			z := rng_f64(r, -1.0, 1.0)
			w := rng_f64(r, -1.0, 1.0)
			tilt := 1.0 if rng_below(r, 3) == 0 else 0.3
			options.orientation = glam.d_quat_from_xyzw(x * tilt, y * tilt, z, w)
		}
		transform_state_set_free_camera_options(s, &options)
	case .Lat_Lng_Zoom:
		center := mln_style.Unwrapped_Lat_Lng(random_place(r))
		zoom := rng_f64(r, -1.0, 20.0)
		transform_state_set_lat_lng_zoom(s, &center, zoom)
	case .Altitude:
		transform_state_set_center_altitude(s, rng_f64(r, -300.0, 4000.0))
	case .Raise:
		share := rng_f64(r, -0.5, 3.0)
		lift := share * view_camera_to_center_distance(view) * view_meters_per_pixel(view)
		hash_bool(h, transform_state_raise_eye(s, lift))
	case .Restore:
		transform_state_restore_desired(s)
	case .Trial:
		if trial, tries := transform_state_terrain_trial(s); tries {
			if rng_below(r, 2) == 0 {
				share := rng_f64(r, 0.0, 1.0)
				tried := &trial.view
				lift := share * view_camera_to_center_distance(tried) * view_meters_per_pixel(tried)
				hash_bool(h, transform_state_raise_eye(&trial, lift))
			}
			hash_state(h, &trial)
			transform_state_display_trial(s, trial)
		}
	case .Recenter:
		center := view_center(view, .Unwrapped)
		location := mln_style.world_mapping_world_from_lat_lng(view_world(view), &center)
		reach := 100.0 / (view_scale(view) * 512.0)
		x := location.x + rng_f64(r, -1.0, 1.0) * (0.0 if rng_below(r, 2) == 0 else reach)
		y := location.y + rng_f64(r, -1.0, 1.0) * (0.0 if rng_below(r, 2) == 0 else reach)
		height := rng_f64(r, -300.0, 4000.0)
		hash_bool(h, transform_state_recenter_on(s, &{world = {x, y}, height = height}))
	case .Hold:
		near := view_center(view, .Unwrapped)
		lat := near.lat + rng_f64(r, -60.0, 60.0) / view_scale(view)
		lon := near.lon + rng_f64(r, -60.0, 60.0) / view_scale(view)
		location := mln_style.lat_lng_saturating(lat, lon, .Unwrapped)
		x := rng_f64(r, 0.1, 0.9) * f64(size.width)
		y := rng_f64(r, 0.1, 0.9) * f64(size.height)
		height := 0.0 if rng_below(r, 2) == 0 else rng_f64(r, -100.0, 3000.0)
		regimes := random_regimes(r)
		latch := random_latch(r, s)
		anchor := Screen_Coordinate{x, y}
		center, err := transform_state_center_for_lat_lng_at(s, &location, &anchor, height)
		hash_bool(h, err == nil)
		if err == nil {
			hash_lat_lng(h, center)
		}
		hash_bool(h, transform_state_hold_location(s, &location, &anchor, height, regimes, latch) == nil)
	case .Commit:
		center := random_place(r)
		zoom := rng_f64(r, -1.0, 20.0)
		pose := transform_state_pose_at(s, center, Mercator_Zoom(zoom))
		pose.bearing = rng_f64(r, -3.2, 3.2)
		pose.pitch = rng_f64(r, -0.4, 1.6)
		if rng_below(r, 3) == 0 {
			pose.roll = rng_f64(r, -3.2, 3.2)
		}
		if rng_below(r, 20) == 0 {
			pose.scale = math.nan_f64()
		}
		fields := [4]Camera_Fields{{}, {.Center}, {.Zoom}, CAMERA_FIELDS_POSITION}
		field := fields[rng_below(r, 4)]
		regimes := random_regimes(r)
		latch := random_latch(r, s)
		hash_f64s(h, transform_state_commit_pose(s, pose, field, regimes, latch))
	case .Plan:
		camera: Camera_Options
		if rng_below(r, 2) == 0 {
			camera.center = random_place(r)
		}
		if rng_below(r, 2) == 0 {
			camera.zoom = rng_f64(r, -1.0, 20.0)
		}
		if rng_below(r, 3) == 0 {
			x := rng_f64(r, 0.0, 1.0) * f64(size.width)
			y := rng_f64(r, 0.0, 1.0) * f64(size.height)
			camera.anchor = Screen_Coordinate{x, y}
		}
		regimes := random_regimes(r)
		center, zoom := transform_state_plan_position(s, &camera, regimes)
		hash_lat_lng(h, center)
		hash_f64s(h, f64(zoom))
		hash_bool(h, camera.anchor != nil)
		hash_bool(h, camera.center != nil)
		if planned, ok := camera.center.?; ok {
			hash_lat_lng(h, planned)
		}
		hash_bool(h, transform_state_screen_clamps_current(s))
	case .Angles:
		transform_state_set_bearing_rad(s, rng_f64(r, -3.2, 3.2))
		transform_state_set_pitch(s, rng_f64(r, 0.0, 1.3))
	case .Viewport:
		padding := random_insets(r)
		transform_state_set_padding(s, &padding)
		offset := random_insets(r)
		transform_state_set_frustum_offset(s, &offset)
		focus_x := rng_f64(r, 0.0, 1.0)
		focus_y := rng_f64(r, 0.0, 1.0)
		transform_state_set_focus(s, Focus{focus_x, focus_y})
		orientation: North_Orientation
		switch rng_below(r, 8) {
		case 0:
			orientation = .Rightwards
		case 1:
			orientation = .Downwards
		case 2:
			orientation = .Leftwards
		}
		transform_state_set_north_orientation(s, orientation)
		transform_state_set_center_clamped_to_ground(s, rng_below(r, 2) == 0)
		x := rng_f64(r, -1.0, 1.0)
		y := rng_f64(r, -1.0, 1.0)
		oblique := rng_below(r, 5) == 0
		transform_state_set_camera_projection(
			s,
			camera_projection_oblique(x, y) if oblique else Camera_Projection_Perspective{},
		)
	case .Rebase:
		hash_f64s(h, transform_state_rebase_copy_for_limits(s))
	case .Terrain:
		elevation := rng_f64(r, -400.0, 3000.0)
		known := rng_below(r, 2) == 0
		transform_state_set_terrain_min_elevation(s, elevation if known else nil)
	case .Apparent:
		center := random_place(r)
		zoom := rng_f64(r, 0.0, 20.0)
		resolved := transform_state_resolve_center_at_apparent_zoom(s, center, Apparent_Zoom(zoom))
		defer resolved_pose_destroy(&resolved)
		hash_resolved(h, &resolved)
	case .Answers:
		zoom := rng_f64(r, 0.0, 20.0)
		latitude := rng_f64(r, -90.0, 90.0)
		to_min, to_max := transform_state_zoom_headroom(s)
		hash_f64s(h, to_min, to_max, transform_state_min_zoom(s))
		hash_f64s(h, f64(transform_state_ground_zoom_at(s, Mercator_Zoom(zoom), latitude)))
		hash_bool(h, transform_state_moves_between_copies(s))
		hash_bool(h, transform_state_is_valid(s))
		camera := transform_state_camera_options(s)
		hash_lat_lng(h, camera.center.?)
		hash_f64s(h, camera.zoom.?, camera.bearing.?, camera.pitch.?, camera.roll.?)
	case .Equal:
		copy_ := transform_state_clone(s)
		defer transform_state_destroy(&copy_)
		hash_bool(h, transform_state_equal(&copy_, s))
		before := view_pitch(view)
		transform_state_set_pitch(s, rng_f64(r, 0.0, 1.0))
		hash_bool(h, transform_state_equal(&copy_, s))
		transform_state_set_pitch(s, before)
		hash_bool(h, transform_state_equal(&copy_, s))
	}
}

STEPS :: 24

// The oracle's `states`: `fixed` is the kind of resolver that every state has,
// nil for one drawn each time.
expect_states :: proc(t: ^testing.T, expected: [Operation]Hash, count: int, fixed: Maybe(int), seed: u64) {
	r := Rng(seed)
	h: [Operation]Hash
	for &hash in h {
		hash = HASH_START
	}
	identity := mln_style.map_projection_identity()
	defer mln_style.map_projection_destroy(&identity)
	for _ in 0 ..< count {
		defer free_all(context.temp_allocator)
		s := transform_state_default() if rng_below(&r, 4) == 0 else transform_state_make(.Screen)
		defer transform_state_destroy(&s)
		hash_state(&h[.Start], &s)
		for op in ([4]Operation{.Size, .Resolver, .Limits, .Lat_Lng_Zoom}) {
			step(&s, op, &r, &h[op], fixed, &identity)
			hash_state(&h[op], &s)
		}
		for _ in 0 ..< STEPS {
			op := Operation(1 + rng_below(&r, 21))
			step(&s, op, &r, &h[op], fixed, &identity)
			hash_state(&h[op], &s)
		}
	}
	for hash, op in h {
		testing.expectf(t, testkit.golden_hash(hash, expected[op]), "%v: got %#16x, not %#16x", op, hash, expected[op])
	}
}

@(test)
port__camera_transform_state__mercator_states_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start        = 0x7987e5d6c1b78425,
		.Size         = 0x03db13420c1e6e02,
		.Resolver     = 0x471367c4b47233d1,
		.Limits       = 0x461adaf3a09b75c9,
		.Deferred     = 0xb37cff2219a11422,
		.Free_Camera  = 0x0792773e3c760489,
		.Lat_Lng_Zoom = 0xadb8b8fc46d609ad,
		.Altitude     = 0x4f583fc63336ec38,
		.Raise        = 0xe520be4787d5d679,
		.Restore      = 0xd9ec28f4877274df,
		.Trial        = 0xb0768dca6329b18c,
		.Recenter     = 0x4f5ffd3b7666c4af,
		.Hold         = 0xff4d1612caf62d7c,
		.Commit       = 0x042597036ba7fc05,
		.Plan         = 0x28df2033b1fee617,
		.Angles       = 0xae0afa21fa324f26,
		.Viewport     = 0x98650b69a308157e,
		.Rebase       = 0xa44700dc277afdc7,
		.Terrain      = 0x603f5bfce1206753,
		.Apparent     = 0x7a2115a54a0da4ff,
		.Answers      = 0x3bad1287e094706f,
		.Equal        = 0xab05eec39e61870f,
	}
	expect_states(t, expected, 4_000, 0, 0x1234_5678_9abc_def1)
}

@(test)
port__camera_transform_state__globe_states_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start        = 0x7987e5d6c1b78425,
		.Size         = 0xfc2c31f975c4140f,
		.Resolver     = 0xb3880cb39adff8e2,
		.Limits       = 0xfc02da253ae409ce,
		.Deferred     = 0xfe6f05f9b1c95c13,
		.Free_Camera  = 0xdd4bfc3dcb5d9fc1,
		.Lat_Lng_Zoom = 0x562479714e4055e3,
		.Altitude     = 0x87cabc7ab6052c2e,
		.Raise        = 0x5b7c32a10e5ed891,
		.Restore      = 0x3a6b0b7315624f44,
		.Trial        = 0x0ff2aca4f06cb6b3,
		.Recenter     = 0xd9285fdc3e9e43ec,
		.Hold         = 0xcbe54fd291bddd7a,
		.Commit       = 0xa568504dbc58f045,
		.Plan         = 0x8c86f03a576f7ef5,
		.Angles       = 0xdfc498c225444968,
		.Viewport     = 0xa0cd546740f70656,
		.Rebase       = 0xce98d9a6b56af792,
		.Terrain      = 0x8ccceaa4614b01c8,
		.Apparent     = 0x172159feafc083d7,
		.Answers      = 0xad462bed02f1d32a,
		.Equal        = 0xbe1cb346448bfa4c,
	}
	expect_states(t, expected, 4_000, 1, 0x2234_5678_9abc_def1)
}

@(test)
port__camera_transform_state__transition_states_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start        = 0x7987e5d6c1b78425,
		.Size         = 0x84eba58510fe5888,
		.Resolver     = 0x59f937d7c3935245,
		.Limits       = 0xf158b3489e24f9e8,
		.Deferred     = 0xe0538c32ec5d5e49,
		.Free_Camera  = 0x09952b08ae73594d,
		.Lat_Lng_Zoom = 0x7b8034643a241751,
		.Altitude     = 0xdfb4a14cbc9f3341,
		.Raise        = 0x22bfc867c240c29b,
		.Restore      = 0x631e7bcdea0782cb,
		.Trial        = 0xa71f51507a8549cd,
		.Recenter     = 0x46b3bdabe32c6acd,
		.Hold         = 0xa67db26403ef22fd,
		.Commit       = 0x9b66c689e591e945,
		.Plan         = 0x5ab29db9518933a1,
		.Angles       = 0x2c6fc5919edff755,
		.Viewport     = 0xc536f42928ed31b6,
		.Rebase       = 0xd39593f39326474d,
		.Terrain      = 0x6e43afef209dd33e,
		.Apparent     = 0xfdc07657e243554b,
		.Answers      = 0x60da3065f114c00a,
		.Equal        = 0xc4b43eca6702f424,
	}
	expect_states(t, expected, 4_000, 2, 0x3234_5678_9abc_def1)
}

@(test)
port__camera_transform_state__identity_states_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start        = 0x7987e5d6c1b78425,
		.Size         = 0x86280a56d7183bf8,
		.Resolver     = 0x8f7cdba5436e8332,
		.Limits       = 0xc6905e9b812fbb0f,
		.Deferred     = 0xab40e83b10acf0f9,
		.Free_Camera  = 0x3b7f6ad35572c4a7,
		.Lat_Lng_Zoom = 0x46c487f2bdfd13ce,
		.Altitude     = 0x88ea264480909ec4,
		.Raise        = 0x6e0ed68e6c696ab0,
		.Restore      = 0xe1a63e8918b88a2a,
		.Trial        = 0x59b56874fa3674b4,
		.Recenter     = 0xc27129c2e5da4de3,
		.Hold         = 0xbe37b12a2cdc4878,
		.Commit       = 0xedb75ce768e36151,
		.Plan         = 0x745197d846701343,
		.Angles       = 0x8fff10b055fde597,
		.Viewport     = 0xd2b54f238e5715a8,
		.Rebase       = 0xcd8d7818cf57f42c,
		.Terrain      = 0xad4d1045e5016d51,
		.Apparent     = 0xb0758202269b056b,
		.Answers      = 0x0c7e3d5861d3b1ea,
		.Equal        = 0x5a544ec11abdd807,
	}
	expect_states(t, expected, 4_000, 3, 0x4234_5678_9abc_def1)
}

@(test)
port__camera_transform_state__by_zoom_states_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start        = 0x7890e2bb879ce525,
		.Size         = 0xaddded92f15ba979,
		.Resolver     = 0xd5d6727a6ccc2ce8,
		.Limits       = 0x73cc0f60d8cbd95e,
		.Deferred     = 0xb8e0af15d8da166e,
		.Free_Camera  = 0x5a9982f70a016745,
		.Lat_Lng_Zoom = 0x67e4da52bed295d7,
		.Altitude     = 0x626c389016fd27a0,
		.Raise        = 0x84e821d5db98884f,
		.Restore      = 0xb8ecf38a0982b74c,
		.Trial        = 0x1e6bf50763a8ce89,
		.Recenter     = 0xb0d509bf23c8d33c,
		.Hold         = 0xaa7a8d865cde00bc,
		.Commit       = 0x97bfa2482f06032b,
		.Plan         = 0x139e40fc78ba3e47,
		.Angles       = 0xad02447fa689fb93,
		.Viewport     = 0x5faa780c5cc9fd97,
		.Rebase       = 0xda03616a2e1d5207,
		.Terrain      = 0x3a5ef99860d536c9,
		.Apparent     = 0x1f80f05564c81216,
		.Answers      = 0x257dd6c784c23c8c,
		.Equal        = 0xc1c15f2e2f4a3f85,
	}
	expect_states(t, expected, 8_000, 4, 0x5234_5678_9abc_def1)
}

@(test)
port__camera_transform_state__mixed_states_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	expected := [Operation]Hash {
		.Start        = 0x7890e2bb879ce525,
		.Size         = 0x4be4d1f5cac4cbcf,
		.Resolver     = 0xc4d8c6d0bc7e0879,
		.Limits       = 0x4f3d61e120caa561,
		.Deferred     = 0xcdad6b3e381362f3,
		.Free_Camera  = 0xac7968364427a326,
		.Lat_Lng_Zoom = 0x8bcbcef0dd439c7a,
		.Altitude     = 0x7f65ab607c291ff2,
		.Raise        = 0x89ae8cf8a5798752,
		.Restore      = 0x60e922d85bdef680,
		.Trial        = 0x96e6f9eea75d2d8f,
		.Recenter     = 0xa848b90a7598fdad,
		.Hold         = 0x72adabddb7e1fe9a,
		.Commit       = 0x8976d62abb756934,
		.Plan         = 0xcc7558f2e3522d5d,
		.Angles       = 0x5447374fcd1a92da,
		.Viewport     = 0xb561d3a85126ba0b,
		.Rebase       = 0xdb0865cbe6aa4b26,
		.Terrain      = 0xe3d5e2aecd54f4b8,
		.Apparent     = 0x1ef4f89c0eeb3483,
		.Answers      = 0xc808ebade6d162d0,
		.Equal        = 0xec70ff7123278f41,
	}
	expect_states(t, expected, 8_000, nil, 0x6234_5678_9abc_def1)
}

// Writes `Fixed(..)` with the projection, or the text `ByZoom(..)`.
projection_resolver_debug_format :: proc(b: ^strings.Builder, self: ^Projection_Resolver) {
	switch &r in self {
	case View_Projection:
		strings.write_string(b, "Fixed(")
		view_projection_debug_format(b, &r)
		strings.write_byte(b, ')')
	case Projection_Resolver_By_Zoom:
		strings.write_string(b, "ByZoom(..)")
	}
}
