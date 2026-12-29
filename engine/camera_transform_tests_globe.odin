#+test
#+private file
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// The globe: its projection and transition, its matrices, conversions and
// occlusion, how it keeps the planet's size, its limits, and its eases,
// flights and fits.

latitude_of :: proc(transform: ^Transform) -> f64 {
	return center(transform).lat
}

longitude_of :: proc(transform: ^Transform) -> f64 {
	return center(transform).lon
}

unwrapped_longitude_of :: proc(transform: ^Transform) -> f64 {
	return unwrapped_center(transform).lon
}

zoom_of :: proc(transform: ^Transform) -> f64 {
	return view_zoom(&transform.state.view)
}

radius_of :: proc(transform: ^Transform) -> f64 {
	return view_globe_radius(&transform.state.view)
}

transition_of :: proc(transform: ^Transform) -> f64 {
	return camera_view_projection_transition(&transform.state.view)
}

zoom_rest_min :: proc(transform: ^Transform, latitude: f64) -> f64 {
	domain := transform_state_domain(&transform.state)
	return camera_domain_zoom(&domain, latitude, false).rest_min
}

location_at_point :: proc(
	transform: ^Transform,
	point: Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) -> mln_style.Lat_Lng {
	point := point
	location, err := transform_screen_coordinate_to_lat_lng(transform, &point, wrap_mode)
	fmt.assertf(err == nil, "%v has no location", point)
	return location
}

point_of :: proc(transform: ^Transform, location: mln_style.Lat_Lng) -> Screen_Coordinate {
	location := location
	return transform_lat_lng_to_screen_coordinate(transform, &location)
}

move :: proc(transform: ^Transform, offset: Screen_Coordinate) {
	offset := offset
	_, err := transform_move_by(transform, &offset, &Animation_Options{})
	fmt.assertf(err == nil, "a move by %v fails", offset)
}

is_occluded :: proc(transform: ^Transform, location: mln_style.Lat_Lng) -> bool {
	location := location
	return transform_is_location_occluded(transform, &location)
}

// Takes ownership of `from` and `to`; free the result with
// `view_projection_destroy`, or give it to a transform.
between :: proc(from, to: mln_style.Map_Projection, transition: f64) -> View_Projection {
	projection, err := view_projection_between(from, to, transition)
	fmt.assertf(err == nil, "the projections don't blend")
	return projection
}

by_zoom :: proc(
	resolve: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection,
) -> Projection_Resolver {
	return Projection_Resolver_By_Zoom(support.arc_closure_from_proc(resolve))
}

limit_bounds :: proc(t: ^testing.T, transform: ^Transform, a, b: mln_style.Lat_Lng, loc := #caller_location) {
	bounds := mln_style.lat_lng_bounds_hull(a, b)
	err := limit(transform, proc(limits: ^Camera_Limits, data: ^mln_style.Lat_Lng_Bounds) {
			limits.bounds = data^
		}, &bounds)
	testing.expect(t, err == nil, loc = loc)
}

limit_min_zoom :: proc(t: ^testing.T, transform: ^Transform, min_zoom: f64, loc := #caller_location) {
	min_zoom := min_zoom
	err := limit(transform, proc(limits: ^Camera_Limits, data: ^f64) {
			limits.min_zoom = data^
		}, &min_zoom)
	testing.expect(t, err == nil, loc = loc)
}

@(test)
camera__transform__tests__globe__the_globe_is_how_far_the_projection_has_gone_toward_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := new_transform()
	defer transform_destroy(&transform)
	testing.expect(t, !view_is_globe(&transform.state.view))
	testkit.expect_ulps_eq(t, 0.0, transition_of(&transform))
	transform_set_projection(
		&transform,
		between(mln_style.map_projection_vertical_perspective(), mln_style.map_projection_mercator(), 0.5),
	)
	testing.expect(t, view_is_globe(&transform.state.view))
	testkit.expect_ulps_eq(t, 0.5, transition_of(&transform))
	// The transition is how far the globe has gone, whichever way the
	// definition reads.
	transform_set_projection(
		&transform,
		between(mln_style.map_projection_vertical_perspective(), mln_style.map_projection_mercator(), 0.25),
	)
	testkit.expect_ulps_eq(t, 0.75, transition_of(&transform))
	transform_set_projection(
		&transform,
		between(mln_style.map_projection_mercator(), mln_style.map_projection_vertical_perspective(), 0.25),
	)
	testkit.expect_ulps_eq(t, 0.25, transition_of(&transform))
	transform_set_projection(&transform, view_projection_mercator())
	testing.expect(t, !view_is_globe(&transform.state.view))
	testkit.expect_ulps_eq(t, 0.0, transition_of(&transform))
}

// A transition past either end, from a literal or an overshooting curve,
// holds at that end's projection.
@(test)
camera__transform__tests__globe__globe_projection_transition_past_either_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(
		&transform,
		between(mln_style.map_projection_mercator(), mln_style.map_projection_vertical_perspective(), 1.5),
	)
	testkit.expect_ulps_eq(t, 1.0, transition_of(&transform))
	transform_jump_to(&transform, &Camera_Options{zoom = 1.0})
	for step in 1 ..= 3 {
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 40.0 + 120.0 * f64(step))})
	}
	testkit.expect_abs_diff_eq(t, 400.0, view_center(&transform.state.view, .Unwrapped).lon, epsilon = 1e-9)
	// Past Mercator the globe leaves as it does at 0, and the center keeps
	// its world copy.
	transform_set_projection(
		&transform,
		between(mln_style.map_projection_vertical_perspective(), mln_style.map_projection_mercator(), 1.5),
	)
	testing.expect(t, !view_is_globe(&transform.state.view))
	testkit.expect_ulps_eq(t, 0.0, transition_of(&transform))
	testkit.expect_abs_diff_eq(t, 400.0, view_center(&transform.state.view, .Unwrapped).lon, epsilon = 1e-9)
}

// An animation that crosses into the globe ends where a jump to its camera
// would, at a zoom only the globe allows.
@(test)
camera__transform__tests__globe__animation_into_the_globe_takes_the_globes_minimum_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	projection :: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection {
		return view_projection_vertical_perspective() if zoom < 3.0 else view_projection_mercator()
	}
	Target :: struct {
		center: mln_style.Lat_Lng,
		zoom:   f64,
	}
	// A viewport taller than the world raises Mercator's minimum zoom, which
	// the globe does not have.
	for size in ([?]mln_style.Size{{512, 512}, {512, 1024}}) {
		for target in ([?]Target{{ll(60.0, 0.0), -0.5}, {ll(0.0, 0.0), 0.0}}) {
			for fly in ([?]bool{false, true}) {
				transform := new_transform()
				defer transform_destroy(&transform)
				testing.expect(t, transform_resize(&transform, size) == nil)
				transform_set_projection(&transform, by_zoom(projection))
				transform_jump_to(&transform, &Camera_Options{center = target.center, zoom = 5.0})
				camera := Camera_Options {
					center = target.center,
					zoom   = target.zoom,
				}
				animation := Animation_Options {
					duration = 1000 * time.Millisecond,
				}
				start := start_clock(&transform)
				if fly {
					transform_fly_to(&transform, &camera, &animation, false)
				} else {
					transform_ease_to(&transform, &camera, &animation)
				}
				// As the map does each frame, the projection follows the zoom.
				for frame in 1 ..= 20 {
					transform_update_transitions(
						&transform,
						time.tick_add(start, time.Duration(50 * frame) * time.Millisecond),
					)
					testing.expect_value(
						t,
						view_is_globe(&transform.state.view),
						transform_state_is_globe_at_zoom(&transform.state, zoom_of(&transform)),
					)
				}
				testing.expect(t, view_is_globe(&transform.state.view))
				testkit.expect_abs_diff_eq(t, target.zoom, zoom_of(&transform), epsilon = 1e-9)
			}
		}
	}
}

@(test)
camera__transform__tests__globe__tile_coordinates_map_onto_the_unit_sphere :: proc(t: ^testing.T) {
	testkit.begin(t)
	on_sphere :: proc(x, y: f64) -> [3]f64 {
		world := unwrapped_tile_id_make(0, 0, 0)
		return vertical_perspective_projection_tile_coordinates_to_sphere(&{x, y}, world)
	}
	half := f64(mln_style.EXTENT) / 2.0
	// (0°, 0°) is the +Z axis; the equator runs through ±X; latitude is Y.
	testkit.expect_abs_diff_eq(t, [3]f64{0, 0, 1}, on_sphere(half, half), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, [3]f64{1, 0, 0}, on_sphere(half * 1.5, half), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, [3]f64{-1, 0, 0}, on_sphere(half * 0.5, half), epsilon = 1e-9)
	north := on_sphere(half, 0.0)
	testing.expect(t, north[1] > 0.99)
	south := on_sphere(half, f64(mln_style.EXTENT))
	testing.expect(t, south[1] < -0.99)
}

@(test)
camera__transform__tests__globe__the_center_draws_at_the_middle_of_the_globe_view :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(37.0, -122.0), 3.0, 20.0, 30.0)
	defer transform_destroy(&transform)
	view := &transform.state.view
	testing.expect(t, view_is_globe(view))

	radius := view_globe_radius(view)
	m := vertical_perspective_projection_globe_view_projection_matrix(view, radius)
	middle := view_center(view, .Unwrapped)
	center_ := vertical_perspective_projection_surface_vector(&middle)
	surface := [4]f64{center_.x, center_.y, center_.z, 1.0}
	clip := glam.d_mat4_mul_vec4(m, surface)
	testkit.expect_abs_diff_eq(t, 0.0, clip[0] / clip[3], epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 0.0, clip[1] / clip[3], epsilon = 1e-6)

	plane := vertical_perspective_projection_clipping_plane(view, radius)
	testing.expect(t, linalg.dot(plane, surface) > 0.0)
	testing.expect(t, linalg.dot(plane, [4]f64{-center_.x, -center_.y, -center_.z, 1.0}) < 0.0)
}

@(test)
camera__transform__tests__globe__the_globes_matrices_follow_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(20.0, -40.0), 2.5, 35.0, 25.0)
	defer transform_destroy(&transform)
	check :: proc(t: ^testing.T, state: ^Transform_State) {
		view := &state.view
		radius := view_globe_radius(view)
		expected := vertical_perspective_projection_globe_view_projection_matrix(view, radius)
		plane := vertical_perspective_projection_clipping_plane(view, radius)
		camera := vertical_perspective_projection_camera_position(view, radius)
		actual := glam.d_mat4_to_cols_array(view_globe_view_projection_matrix(view))
		for value, i in glam.d_mat4_to_cols_array(expected) {
			testkit.expect_ulps_eq(t, value, actual[i])
		}
		clipping_plane := view_globe_clipping_plane(view)
		for value, i in plane {
			testkit.expect_ulps_eq(t, value, clipping_plane[i])
		}
		camera_position := view_globe_camera_position(view)
		for value, i in camera {
			testkit.expect_ulps_eq(t, value, camera_position[i])
		}
		round_trip := glam.d_mat4_mul_mat4(
			view_globe_view_projection_matrix(view),
			view_inverse_globe_view_projection_matrix(view),
		)
		for value, i in glam.d_mat4_to_cols_array(round_trip) {
			testkit.expect_abs_diff_eq(t, 1.0 if i % 5 == 0 else 0.0, value, epsilon = 1e-9)
		}
	}
	check(t, &transform.state)
	transform_jump_to(
		&transform,
		&Camera_Options{center = ll(-30.0, 100.0), zoom = 4.0, pitch = 50.0, bearing = -80.0},
	)
	check(t, &transform.state)
	testing.expect(t, transform_resize(&transform, {1024, 300}) == nil)
	check(t, &transform.state)
}

@(test)
camera__transform__tests__globe__globe_points_convert_to_locations_and_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(20.0, -40.0), 2.5, 35.0, 25.0)
	defer transform_destroy(&transform)
	for point in ([?]Screen_Coordinate{sc(400.0, 300.0), sc(300.0, 200.0), sc(500.0, 420.0)}) {
		location := location_at_point(&transform, point, .Wrapped)
		back := point_of(&transform, location)
		testkit.expect_abs_diff_eq(t, point.x, back.x, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, point.y, back.y, epsilon = 1e-6)
	}
	center_ := location_at_point(&transform, sc(400.0, 300.0), .Wrapped)
	testkit.expect_abs_diff_eq(t, 20.0, center_.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, -40.0, center_.lon, epsilon = 1e-9)
}

@(test)
camera__transform__tests__globe__off_globe_pixels_snap_to_the_horizon :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 0.0), 0.5, 0.0, 0.0)
	defer transform_destroy(&transform)
	// Zoom 0.5 shows the whole globe with room around it; a corner pixel is
	// off the planet.
	corner := location_at_point(&transform, sc(0.0, 0.0), .Wrapped)
	latitude, longitude := corner.lat, corner.lon
	testing.expect(t, latitude < 90.0)
	testing.expect(t, latitude > 0.0)
	testing.expect(t, longitude < 0.0)
	// The snap lands on the horizon: from a camera `d` radii out, that circle
	// is acos(1 / d) from the center.
	camera := view_globe_camera_position(&transform.state.view)
	horizon := support.acos(1.0 / linalg.length(camera))
	angle := support.acos(math.cos(mln_style.deg2rad(latitude)) * math.cos(mln_style.deg2rad(longitude)))
	testkit.expect_abs_diff_eq(t, horizon, angle, epsilon = 1e-6)
}

@(test)
camera__transform__tests__globe__poles_are_reachable_and_zoom_follows_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 0.0), 0.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	radius_at_equator := radius_of(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(80.0, 0.0)})
	testkit.expect_abs_diff_eq(t, 80.0, latitude_of(&transform), epsilon = 1e-9)
	// Moving the center towards the pole lowers the zoom by log2(cos 80),
	// below the map's minimum zoom of 0, so the planet keeps its size on
	// screen.
	log2_cos80 := support.log2(math.cos(mln_style.deg2rad(80.0)))
	testkit.expect_abs_diff_eq(t, log2_cos80, zoom_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, radius_at_equator, radius_of(&transform), epsilon = 1e-6)
	transform_jump_to(&transform, &Camera_Options{center = ll(80.0, 0.0), zoom = 3.0})
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0)})
	testkit.expect_abs_diff_eq(t, 3.0 - log2_cos80, zoom_of(&transform), epsilon = 1e-9)

	// Past the Mercator range the center goes as far toward the pole as the
	// zoom it lands on allows, and the zoom follows the edge of the range:
	// the planet keeps its size. A drag over the pole stops where the zoom
	// lets the center go.
	radius_before := radius_of(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(89.0, 0.0)})
	testkit.expect_abs_diff_eq(t, 89.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 1.990_708_980_535_593_3, zoom_of(&transform), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, radius_before, radius_of(&transform), epsilon = 1e-6)
	move(&transform, sc(0.0, 300.0))
	testkit.expect_abs_diff_eq(t, 89.506_324_079_436_35, latitude_of(&transform), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, radius_before, radius_of(&transform), epsilon = 1e-6)
}

@(test)
camera__transform__tests__globe__bounds_keep_the_center_inside__case_1_height_only :: proc(t: ^testing.T) {
	testkit.begin(t)
	bounds_keep_the_center_inside(t, .Height_Only)
}

@(test)
camera__transform__tests__globe__bounds_keep_the_center_inside__case_2_width_and_height :: proc(t: ^testing.T) {
	testkit.begin(t)
	bounds_keep_the_center_inside(t, .Width_And_Height)
}

@(test)
camera__transform__tests__globe__bounds_keep_the_center_inside__case_3_screen :: proc(t: ^testing.T) {
	testkit.begin(t)
	bounds_keep_the_center_inside(t, .Screen)
}

bounds_keep_the_center_inside :: proc(t: ^testing.T, mode: Constrain_Mode) {
	Captures :: struct {
		mode:   Constrain_Mode,
		bounds: mln_style.Lat_Lng_Bounds,
	}
	captures := Captures{mode, mln_style.lat_lng_bounds_hull(ll(40.0, -10.0), ll(70.0, 40.0))}
	bounds := &captures.bounds
	transform := globe(ll(56.0, 11.0), 4.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits, captures: ^Captures) {
			limits.constrain_mode = captures.mode
			limits.bounds = captures.bounds
		}, &captures)
	testing.expect(t, err == nil)
	testkit.expect_abs_diff_eq(t, 56.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 11.0, longitude_of(&transform), epsilon = 1e-9)
	for outside in ([?]mln_style.Lat_Lng{ll(56.0, -65.0), ll(80.0, 11.0), ll(56.0, 50.0), ll(30.0, 11.0)}) {
		transform_jump_to(&transform, &Camera_Options{center = outside, zoom = 4.0})
		// The center comes back from the world square, so one clamped to
		// an edge can land a unit in the last place outside it.
		center_ := center(&transform)
		inside := mln_style.lat_lng_bounds_constrain(bounds, center_)
		testkit.expect_ulps_eq(t, center_.lat, inside.lat)
		testkit.expect_ulps_eq(t, center_.lon, inside.lon)
	}
	// A center the whole screen fits around stays where it was asked for.
	transform_jump_to(&transform, &Camera_Options{center = ll(55.0, 15.0), zoom = 4.0})
	testkit.expect_abs_diff_eq(t, 55.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 15.0, longitude_of(&transform), epsilon = 1e-9)
	if mode == .Screen {
		// The screen has to fit inside the bounds, so zooming out is
		// stopped short.
		transform_jump_to(&transform, &Camera_Options{center = ll(56.0, 11.0), zoom = 1.0})
		testing.expect(t, zoom_of(&transform) > 1.0)
		testing.expect(t, mln_style.lat_lng_bounds_contains(bounds, center(&transform)))
	}
}

@(test)
camera__transform__tests__globe__min_zoom_follows_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 0.0), 2.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	testkit.expect_ulps_eq(t, 0.0, transform_state_min_zoom(&transform.state))
	testkit.expect_ulps_eq(t, 0.0, zoom_rest_min(&transform, 0.0))
	testkit.expect_abs_diff_eq(t, -1.0, zoom_rest_min(&transform, 60.0), epsilon = 1e-12)
	testkit.expect_abs_diff_eq(
		t,
		support.log2(math.cos(mln_style.deg2rad(80.0))),
		zoom_rest_min(&transform, 80.0),
		epsilon = 1e-12,
	)

	// Zoom requests clamp to the floor at the requested center, not at the
	// equator's.
	transform_jump_to(&transform, &Camera_Options{center = ll(80.0, 0.0), zoom = -5.0})
	testkit.expect_abs_diff_eq(t, zoom_rest_min(&transform, 80.0), zoom_of(&transform), epsilon = 1e-9)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = -1.0})
	testkit.expect_ulps_eq(t, 0.0, zoom_of(&transform))
	testing.expect_value(t, view_integer_zoom(&transform.state.view), 0)

	// Integer zoom never wraps below zero.
	transform_jump_to(&transform, &Camera_Options{center = ll(80.0, 0.0), zoom = -2.0})
	testkit.expect_abs_diff_eq(t, -2.0, zoom_of(&transform), epsilon = 1e-9)
	testing.expect_value(t, view_integer_zoom(&transform.state.view), 0)

	// Mercator keeps the plain minimum.
	transform_set_projection(&transform, view_projection_mercator())
	testkit.expect_ulps_eq(t, transform_state_min_zoom(&transform.state), zoom_rest_min(&transform, 80.0))
	transform_jump_to(&transform, &Camera_Options{center = ll(80.0, 0.0), zoom = -2.0})
	testing.expect(t, zoom_of(&transform) >= 0.0)
}

@(test)
camera__transform__tests__globe__camera_follows_the_globe_below_the_minimum_scale :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(80.0, 0.0), 8.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	limit_min_zoom(t, &transform, 6.0)
	transform_jump_to(&transform, &Camera_Options{center = ll(80.0, 90.0), zoom = 0.0})
	testkit.expect_abs_diff_eq(t, zoom_rest_min(&transform, 80.0), zoom_of(&transform), epsilon = 1e-9)
	testing.expect(t, zoom_of(&transform) < 6.0)
	testing.expect(t, transform_state_is_valid(&transform.state))
	position, has_position := view_free_camera_options(&transform.state.view).position.?
	testing.expect(t, has_position)
	testkit.expect_abs_diff_eq(t, 0.75, position[0], epsilon = 1e-12)
	testkit.expect_abs_diff_eq(
		t,
		0.5 - support.ln(support.tan(f64(math.PI) / 4.0 + mln_style.deg2rad(80.0) / 2.0)) / f64(math.TAU),
		position[1],
		epsilon = 1e-12,
	)
}

@(test)
camera__transform__tests__globe__the_globes_scale_stops_changing_at_the_mercator_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		vertical_perspective_projection_planet_scale(mln_style.LATITUDE_MAX),
		vertical_perspective_projection_planet_scale(90.0),
	)
}

// A camera's latitude, longitude and zoom.
At :: struct {
	latitude:  f64,
	longitude: f64,
	zoom:      f64,
}

@(test)
camera__transform__tests__globe__globe_eases_and_flights_keep_the_planets_size__case_1_ease_north_at_low_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_eases_and_flights_keep_the_planets_size(t, false, 1.0, ll(40.0, 0.0), nil, nil, 0.615_499_999_622_363_8)
}

@(test)
camera__transform__tests__globe__globe_eases_and_flights_keep_the_planets_size__case_2_fly_north_at_low_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_eases_and_flights_keep_the_planets_size(
		t,
		true,
		1.0,
		ll(40.0, 0.0),
		nil,
		At{20.0, 0.0, 0.874_931_581_462_772_6},
		0.615_499_999_622_363_8,
	)
}

@(test)
camera__transform__tests__globe__globe_eases_and_flights_keep_the_planets_size__case_3_ease_north :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_eases_and_flights_keep_the_planets_size(
		t,
		false,
		3.0,
		ll(60.0, 0.0),
		nil,
		At{30.0, 0.0, 2.792_481_250_360_578},
		2.0,
	)
}

@(test)
camera__transform__tests__globe__globe_eases_and_flights_keep_the_planets_size__case_4_ease_diagonally :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_eases_and_flights_keep_the_planets_size(
		t,
		false,
		3.0,
		ll(60.0, 60.0),
		nil,
		At{30.0, 25.026_136_930_423_718, 2.792_481_250_360_578},
		2.0,
	)
}

@(test)
camera__transform__tests__globe__globe_eases_and_flights_keep_the_planets_size__case_5_ease_and_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_eases_and_flights_keep_the_planets_size(
		t,
		false,
		3.0,
		ll(60.0, 0.0),
		5.0,
		At{42.426_406_871_192_85, 0.0, 4.061_975_143_542_488_5},
		5.0,
	)
}

@(test)
camera__transform__tests__globe__globe_eases_and_flights_keep_the_planets_size__case_6_fly_diagonally :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_eases_and_flights_keep_the_planets_size(
		t,
		true,
		3.0,
		ll(60.0, 60.0),
		nil,
		At{30.0, 25.026_136_930_425_196, 1.817_620_920_971_708_5},
		2.0,
	)
}

@(test)
camera__transform__tests__globe__globe_eases_and_flights_keep_the_planets_size__case_7_fly_and_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_eases_and_flights_keep_the_planets_size(
		t,
		true,
		3.0,
		ll(60.0, 60.0),
		6.0,
		At{56.470_588_235_293_114, 54.663_652_625_664_554, 2.404_575_237_295_786},
		6.0,
	)
}

// An ease or a flight on the globe keeps the planet's size as the center's
// latitude changes: without a zoom it ends at the zoom that keeps it, and
// its frames follow the globe's path, here halfway on a linear easing.
globe_eases_and_flights_keep_the_planets_size :: proc(
	t: ^testing.T,
	fly: bool,
	start_zoom: f64,
	target: mln_style.Lat_Lng,
	target_zoom: Maybe(f64),
	halfway: Maybe(At),
	end_zoom: f64,
) {
	transform := square_globe(ll(0.0, 0.0), start_zoom)
	defer transform_destroy(&transform)
	radius := radius_of(&transform)
	camera := Camera_Options {
		center = target,
		zoom   = target_zoom,
	}
	animation := linear_second()
	start := start_clock(&transform)
	if fly {
		transform_fly_to(&transform, &camera, &animation, false)
	} else {
		transform_ease_to(&transform, &camera, &animation)
	}
	if at, has_halfway := halfway.?; has_halfway {
		run_to(&transform, start, 0.5)
		testkit.expect_abs_diff_eq(t, at.latitude, latitude_of(&transform), epsilon = 1e-8)
		testkit.expect_abs_diff_eq(t, at.longitude, longitude_of(&transform), epsilon = 1e-8)
		testing.expectf(t, abs(at.zoom - zoom_of(&transform)) < 1e-9, "halfway at zoom %v", zoom_of(&transform))
	}
	run_to(&transform, start, 1.0)
	testing.expect(t, !transform_in_transition(&transform))
	testkit.expect_abs_diff_eq(t, target.lat, latitude_of(&transform), epsilon = 1e-8)
	testkit.expect_abs_diff_eq(t, target.lon, longitude_of(&transform), epsilon = 1e-8)
	testkit.expect_abs_diff_eq(t, end_zoom, zoom_of(&transform), epsilon = 1e-9)
	if target_zoom == nil {
		testkit.expect_abs_diff_eq(t, radius, radius_of(&transform), epsilon = 1e-6)
	}
}

@(test)
camera__transform__tests__globe__fly_stays_above_the_minimum_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(ll(0.0, 0.0), 20.0)
	defer transform_destroy(&transform)
	animation := linear_second()
	animation.min_zoom = 10.0
	start := start_clock(&transform)
	transform_fly_to(&transform, &Camera_Options{center = ll(0.0, 1.0), zoom = 20.0}, &animation, false)
	lowest := 20.0
	for frame in 1 ..= 10 {
		run_to(&transform, start, f64(frame) / 10.0)
		lowest = support.min_num(lowest, zoom_of(&transform))
	}
	testing.expectf(t, lowest >= 10.0 - 1e-5, "%v", lowest)
	testing.expectf(t, lowest <= 10.01, "%v", lowest)
	testkit.expect_abs_diff_eq(t, 20.0, zoom_of(&transform), epsilon = 1e-9)
}

@(test)
camera__transform__tests__globe__a_pan_keeps_the_new_planet_size_after_another_command_takes_over_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := square_globe(ll(0.0, 0.0), 3.0)
	defer transform_destroy(&transform)
	animation := linear_second()
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{center = ll(60.0, 0.0), zoom = 3.0}, &animation)
	run_to(&transform, start, 0.5)
	testkit.expect_abs_diff_eq(t, zoom_of(&transform), 3.0, epsilon = 1e-9)

	transform_jump_to(&transform, &Camera_Options{zoom = 4.0})
	radius := radius_of(&transform)
	run_to(&transform, start, 1.0)
	testkit.expect_abs_diff_eq(t, latitude_of(&transform), 60.0, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, radius_of(&transform), radius, epsilon = 1e-9)
}

@(test)
camera__transform__tests__globe__a_pan_keeps_the_globe_size_at_the_latitude_the_bounds_allow :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(ll(0.0, 0.0), 5.0)
	defer transform_destroy(&transform)
	limit_bounds(t, &transform, ll(-30.0, -10.0), ll(30.0, 10.0))
	radius := radius_of(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(70.0, 0.0)})
	testkit.expect_abs_diff_eq(t, 30.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, radius, radius_of(&transform), epsilon = 1e-9)
}

@(test)
camera__transform__tests__globe__a_globe_flight_uses_the_apparent_floor_once_at_high_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(ll(60.0, -90.0), 12.0)
	defer transform_destroy(&transform)
	limit_min_zoom(t, &transform, 5.0)
	animation := linear_second()
	start := start_clock(&transform)
	transform_fly_to(&transform, &Camera_Options{center = ll(60.0, 90.0)}, &animation, false)
	run_to(&transform, start, 0.5)
	testkit.expect_abs_diff_eq(t, f64(view_apparent_zoom(&transform.state.view)), 5.0, epsilon = 1e-4)
}

// A globe fit whose zoom is capped below the minimum takes the minimum,
// which the camera can take.
@(test)
camera__transform__tests__globe__a_globe_fit_capped_below_the_minimum_zoom_takes_the_minimum :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(ll(0.0, 0.0), 0.0)
	defer transform_destroy(&transform)
	bounds := mln_style.lat_lng_bounds_hull(ll(16.0, -133.0), ll(50.0, -68.0))
	corners := [?]mln_style.Lat_Lng {
		mln_style.lat_lng_bounds_northwest(&bounds),
		bounds.sw,
		mln_style.lat_lng_bounds_southeast(&bounds),
		bounds.ne,
	}
	fitted, err := camera_for_lat_lngs(corners[:], &transform, &Edge_Insets{}, nil, -1.0)
	testing.expect(t, err == nil)
	zoom, has_zoom := fitted.zoom.?
	testing.expect(t, has_zoom)
	testkit.expect_abs_diff_eq(t, transform_state_min_zoom(&transform.state), zoom, epsilon = 1e-9)
}

// A globe fit around a center zooms in only as far as keeps the area on the
// side of the planet the camera sees, and takes the lowest zoom for an area
// that is never on that side.
@(test)
camera__transform__tests__globe__a_globe_fit_around_a_center_keeps_the_area_in_front_of_the_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := square_globe(ll(0.0, 0.0), 0.0)
	defer transform_destroy(&transform)
	center_ := ll(0.0, 0.0)
	fitted_zoom :: proc(t: ^testing.T, transform: ^Transform, center_, location: mln_style.Lat_Lng) -> f64 {
		fitted, err := camera_for_lat_lngs({location}, transform, &Edge_Insets{}, center_, math.INF_F64)
		testing.expect(t, err == nil)
		zoom, has_zoom := fitted.zoom.?
		testing.expect(t, has_zoom)
		return zoom
	}
	// Free it with `transform_destroy`.
	at :: proc(transform: ^Transform, center_: mln_style.Lat_Lng, zoom: f64) -> Transform {
		shown := transform_from_state(transform_state_clone(&transform.state))
		transform_jump_to(&shown, &Camera_Options{center = center_, zoom = zoom})
		return shown
	}

	for longitude in ([?]f64{76.0, 78.0, 80.0, 82.0, 84.0}) {
		near_the_horizon := ll(0.0, longitude)
		zoom := fitted_zoom(t, &transform, center_, near_the_horizon)
		fits := at(&transform, center_, zoom)
		defer transform_destroy(&fits)
		testing.expectf(t, !is_occluded(&fits, near_the_horizon), "%v at %v", longitude, zoom)
		past := at(&transform, center_, zoom + 1e-4)
		defer transform_destroy(&past)
		testing.expectf(t, is_occluded(&past, near_the_horizon), "%v past %v", longitude, zoom)
	}

	min_zoom := transform_state_min_zoom(&transform.state)
	testkit.expect_abs_diff_eq(t, min_zoom, fitted_zoom(t, &transform, center_, ll(0.0, 120.0)), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, min_zoom, fitted_zoom(t, &transform, center_, ll(0.0, 180.0)), epsilon = 1e-9)
}

@(test)
camera__transform__tests__globe__globe_occludes_the_far_side_and_corrects_for_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(40.0, 0.0), 1.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	view := &transform.state.view
	tile_id := unwrapped_tile_id_make(1, 0, 0)
	projector := tile_projector_make(view, tile_id)
	extent := f64(mln_style.EXTENT)

	// The bottom-right corner (lat 0, lng 0) faces the camera; the bottom-left
	// one (lng -180, lat 0) is behind it.
	testing.expect(t, !tile_projector_project(&projector, &{extent, extent}, 0.0).occluded)
	testing.expect(t, tile_projector_project(&projector, &{0.0, extent}, 0.0).occluded)

	cos40 := math.cos(mln_style.deg2rad(40.0))
	testkit.expect_abs_diff_eq(t, cos40, tile_projector_map_aligned_scale(&projector), epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, 1.0 / cos40, projection_pixel_scale(view_projection(view), view), epsilon = 1e-12)
	// Tile y of latitude 60 in tile 1/0/0.
	sixty_north := ll(60.0, 0.0)
	tile_y := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &sixty_north).y * 2.0 * extent
	testkit.expect_abs_diff_eq(
		t,
		cos40 / math.cos(mln_style.deg2rad(60.0)),
		tile_projector_map_aligned_scale_at(&projector, &{100.0, tile_y}),
		epsilon = 1e-6,
	)
	testkit.expect_abs_diff_eq(
		t,
		cos40,
		tile_projector_map_aligned_scale_at(&projector, &{100.0, extent}),
		epsilon = 1e-6,
	)
}

@(test)
camera__transform__tests__globe__globe_size_corrections_through_the_transition__case_1_mid_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_size_corrections_through_the_transition(
		t,
		52.499_167,
		0.5,
		0.608_772_963_185_440_3,
		1.321_324_254_256_826,
		1.263_760_008_806_9,
	)
}

@(test)
camera__transform__tests__globe__globe_size_corrections_through_the_transition__case_2_partway_to_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_size_corrections_through_the_transition(t, 60.0, 0.25, 0.5, 1.25, 1.063_647_309_832_257_2)
}

@(test)
camera__transform__tests__globe__globe_size_corrections_through_the_transition__case_3_fully_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	globe_size_corrections_through_the_transition(t, 60.0, 1.0, 0.5, 2.0, 1.254_589_239_329_028_3)
}

@(test)
camera__transform__tests__globe__globe_size_corrections_through_the_transition__case_4_equator :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe_size_corrections_through_the_transition(t, 0.0, 0.5, 1.0, 1.0, 1.754_589_239_329_027_9)
}

// Through the projection transition, map-aligned circles keep the globe's
// size, which the shaders blend with Mercator's geometry, while pitched text
// and line widths blend their globe size with Mercator's.
globe_size_corrections_through_the_transition :: proc(
	t: ^testing.T,
	latitude, transition, circle, pixel, pitched: f64,
) {
	transform := sized(256, 256)
	defer transform_destroy(&transform)
	transform_set_projection(
		&transform,
		between(mln_style.map_projection_mercator(), mln_style.map_projection_vertical_perspective(), transition),
	)
	transform_jump_to(&transform, &Camera_Options{center = ll(latitude, 13.418_056), zoom = 11.5})
	view := &transform.state.view
	projection := view_projection(view)
	testkit.expect_abs_diff_eq(t, circle, projection_map_aligned_scale(projection, view), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, pixel, projection_pixel_scale(projection, view), epsilon = 1e-9)
	// An anchor a quarter of the way down the zoom 0 tile, at 66.5 degrees
	// north.
	testkit.expect_abs_diff_eq(
		t,
		pitched,
		projection_map_aligned_scale_at(projection, view, &{4096.0, 2048.0}, unwrapped_tile_id_make(0, 0, 0)),
		epsilon = 1e-9,
	)
}

@(test)
camera__transform__tests__globe__globe_max_pitch_scale_factor__case_1_mid_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe_max_pitch_scale_factor(t, ll(20.0, 30.0), 1.0, 50.0, 1.659_065_925_812_732)
}

@(test)
camera__transform__tests__globe__globe_max_pitch_scale_factor__case_2_equator :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe_max_pitch_scale_factor(t, ll(0.0, 0.0), 1.0, 60.0, 2.366_025_403_784_242_5)
}

@(test)
camera__transform__tests__globe__globe_max_pitch_scale_factor__case_3_zoomed_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	globe_max_pitch_scale_factor(t, ll(20.0, 30.0), 2.0, 50.0, 1.659_065_925_812_257_8)
}

// A query on the globe is padded by the flat map's pitch factor, taken at
// the screen corner's unclamped Mercator position.
globe_max_pitch_scale_factor :: proc(t: ^testing.T, center_: mln_style.Lat_Lng, zoom, pitch, factor: f64) {
	transform := fixed_sized(512, 512)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform_jump_to(&transform, &Camera_Options{center = center_, zoom = zoom, pitch = pitch})
	testkit.expect_abs_diff_eq(t, factor, view_max_pitch_scale_factor(&transform.state.view), epsilon = 1e-4)
}

@(test)
camera__transform__tests__globe__globe_location_occlusion :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 0.0), 1.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	testing.expect(t, !is_occluded(&transform, ll(0.0, 0.0)))
	testing.expect(t, !is_occluded(&transform, ll(0.0, 60.0)))
	testing.expect(t, !is_occluded(&transform, ll(-60.0, 0.0)))
	testing.expect(t, is_occluded(&transform, ll(0.0, 100.0)))
	testing.expect(t, is_occluded(&transform, ll(0.0, 180.0)))
	testing.expect(t, is_occluded(&transform, ll(-30.0, -120.0)))

	transform_destroy(&transform)
	transform = globe(ll(0.0, 180.0), 1.0, 0.0, 0.0)
	testing.expect(t, is_occluded(&transform, ll(0.0, 0.0)))
	testing.expect(t, !is_occluded(&transform, ll(0.0, 180.0)))

	transform_set_projection(&transform, view_projection_mercator())
	testing.expect(t, !is_occluded(&transform, ll(0.0, 0.0)))

	unsized_transform := new_transform()
	defer transform_destroy(&unsized_transform)
	transform_set_projection(&unsized_transform, view_projection_vertical_perspective())
	testing.expect(t, !is_occluded(&unsized_transform, ll(0.0, 180.0)))
}

// A globe's camera keeps the world copy its center is given in, reports it,
// and converts the screen in it, and a pan across the antimeridian carries
// the center on into the next copy.
@(test)
camera__transform__tests__globe__a_globe_center_keeps_its_world_copy :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 179.0), 1.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	for longitude in ([?]f64{-179.0, 181.0}) {
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, longitude)})
		reported, has_center := transform_camera_options(&transform).center.?
		testing.expect(t, has_center)
		testkit.expect_abs_diff_eq(t, longitude, reported.lon, epsilon = 1e-9)
		middle := point_of(&transform, ll(0.0, longitude))
		under := location_at_point(&transform, middle, .Unwrapped)
		testkit.expect_abs_diff_eq(t, longitude, under.lon, epsilon = 1e-6)
	}
	move(&transform, sc(-40.0, 0.0))
	testing.expect(t, unwrapped_longitude_of(&transform) > 181.0)
}

// Leaving the globe applies Mercator's limits again, its lowest zoom for the
// view's height, and keeps the center.
@(test)
camera__transform__tests__globe__leaving_the_globe_constrains_the_camera :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(400, 800)
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 0.3})
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 120.0)})
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, -150.0)})
	testkit.expect_abs_diff_eq(t, 0.3, zoom_of(&transform), epsilon = 1e-9)

	transform_set_projection(&transform, view_projection_mercator())
	testkit.expect_abs_diff_eq(t, support.log2(f64(800.0) / f64(512.0)), zoom_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, -150.0, unwrapped_longitude_of(&transform), epsilon = 1e-9)
}

@(test)
camera__transform__tests__globe__zooming_off_the_globe_keeps_the_visible_longitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Free it with `transform_destroy`.
	make_transform :: proc(t: ^testing.T) -> Transform {
		transform := globe(ll(0.0, 210.0), 10.0, 0.0, 0.0)
		err := limit(&transform, proc(limits: ^Camera_Limits) {
			limits.constrain_mode = .Width_And_Height
		})
		testing.expect(t, err == nil)
		transform_set_projection(
			&transform,
			by_zoom(proc(env: rawptr, z: f64, allocator: runtime.Allocator) -> View_Projection {
					return view_projection_vertical_perspective() if z < 12.0 else view_projection_mercator()
				}),
		)
		return transform
	}
	animation := linear_second()

	// Immediate jump off the globe from copy +1 (210° == -150°) keeps the visible meridian.
	jumped := make_transform(t)
	defer transform_destroy(&jumped)
	transform_jump_to(&jumped, &Camera_Options{zoom = 14.0})
	testkit.expect_abs_diff_eq(t, -150.0, unwrapped_longitude_of(&jumped), epsilon = 1e-9)

	// A center-and-zoom ease off the globe carries the whole-turn rebase into
	// later flat frames and the endpoint.
	eased := make_transform(t)
	defer transform_destroy(&eased)
	start := start_clock(&eased)
	transform_ease_to(&eased, &Camera_Options{center = ll(0.0, 220.0), zoom = 14.0}, &animation)
	prev := -150.0
	for frac in ([?]f64{0.6, 0.8}) {
		run_to(&eased, start, frac)
		testing.expectf(t, !view_is_globe(&eased.state.view), "frac %v", frac)
		lon := unwrapped_longitude_of(&eased)
		testing.expectf(t, prev < lon && lon < -140.0, "frac %v: %v (prev %v)", frac, lon, prev)
		prev = lon
	}
	run_to_end(&eased, start)
	testkit.expect_abs_diff_eq(t, -140.0, unwrapped_longitude_of(&eased), epsilon = 1e-6)

	// An anchored zoom off the globe shifts the held coordinate with the rebase
	// so neither the handoff frame nor later flat frames jump to the east wall.
	anchored := make_transform(t)
	defer transform_destroy(&anchored)
	middle := point_of(&anchored, ll(0.0, 210.0))
	start = start_clock(&anchored)
	transform_ease_to(&anchored, &Camera_Options{zoom = 14.0, anchor = middle}, &animation)
	for frac in ([?]f64{0.6, 0.8, 1.0}) {
		run_to(&anchored, start, frac)
		testing.expectf(t, !view_is_globe(&anchored.state.view), "frac %v", frac)
		testkit.expect_abs_diff_eq(t, -150.0, unwrapped_longitude_of(&anchored), epsilon = 1e-4)
	}

	// Switching projection directly mid-ease shifts the surviving path into copy 0.
	switched := make_transform(t)
	defer transform_destroy(&switched)
	transform_set_projection(&switched, view_projection_vertical_perspective())
	start = start_clock(&switched)
	transform_ease_to(&switched, &Camera_Options{center = ll(0.0, 220.0)}, &animation)
	run_to(&switched, start, 0.25)
	transform_set_projection(&switched, view_projection_mercator())
	run_to(&switched, start, 0.75)
	mid := unwrapped_longitude_of(&switched)
	testing.expectf(t, -150.0 < mid && mid < -140.0, "mid: %v", mid)
	run_to_end(&switched, start)
	testkit.expect_abs_diff_eq(t, -140.0, unwrapped_longitude_of(&switched), epsilon = 1e-6)

	// An active latitude pan spring started on the globe at 210° stays at
	// -150° after switching to walled Mercator instead of undoing the rebase.
	sprung := make_transform(t)
	defer transform_destroy(&sprung)
	transform_set_projection(&sprung, view_projection_vertical_perspective())
	err := limit(&sprung, proc(limits: ^Camera_Limits) {
		limits.elasticity = CAMERA_ELASTICITY_DEFAULT
	})
	testing.expect(t, err == nil)
	transform_jump_to(&sprung, &Camera_Options{center = ll(85.0, 210.0), zoom = 6.0})
	start = start_clock(&sprung)
	_, delta_err := transform_apply_camera_delta(&sprung, &Camera_Delta{offset = sc(0.0, 200.0), phase = .Begin})
	testing.expect_value(t, delta_err, Camera_Error.None)
	_, delta_err = transform_apply_camera_delta(&sprung, &Camera_Delta{phase = .End})
	testing.expect_value(t, delta_err, Camera_Error.None)
	testing.expect(t, transform_in_transition(&sprung))
	transform_set_projection(&sprung, view_projection_mercator())
	run_to(&sprung, start, 0.1)
	testkit.expect_abs_diff_eq(t, -150.0, unwrapped_longitude_of(&sprung), epsilon = 1e-4)
	run_to_end(&sprung, start)
	testkit.expect_abs_diff_eq(t, -150.0, unwrapped_longitude_of(&sprung), epsilon = 1e-4)
}

// On a bounded globe, an ease between two longitudes travels inside the bounds
// instead of crossing the antimeridian outside them.
@(test)
camera__transform__tests__globe__a_bounded_globe_ease_travels_inside_its_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 160.0), 3.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	limit_bounds(t, &transform, ll(-60.0, -170.0), ll(60.0, 170.0))
	animation := linear_second()
	start := start_clock(&transform)
	transform_ease_to(&transform, &Camera_Options{center = ll(0.0, -160.0)}, &animation)
	run_to(&transform, start, 0.5)
	testkit.expect_abs_diff_eq(t, 0.0, unwrapped_longitude_of(&transform), epsilon = 1e-6)
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, -160.0, unwrapped_longitude_of(&transform), epsilon = 1e-6)
}

// Bounds across the antimeridian keep a globe center past 180 degrees, which
// the globe hands over wrapped.
@(test)
camera__transform__tests__globe__globe_bounds_across_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := globe(ll(0.0, 150.0), 3.0, 0.0, 0.0)
	defer transform_destroy(&transform)
	limit_bounds(t, &transform, ll(-10.0, 120.0), ll(10.0, 240.0))
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 175.0)})
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, -175.0)})
	testkit.expect_abs_diff_eq(t, 185.0, unwrapped_longitude_of(&transform), epsilon = 1e-9)

	// A drag east across the antimeridian.
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 179.0)})
	move(&transform, sc(-100.0, 0.0))
	testing.expect(t, unwrapped_longitude_of(&transform) > 180.0)
	testing.expect(t, unwrapped_longitude_of(&transform) < 240.0)
}

// Bounds across the antimeridian keep the center in their own range, past 180
// degrees: the camera reports it there, so jumping back to the reported camera
// does not move the map, on either projection.
@(test)
camera__transform__tests__globe__camera_round_trips_inside_bounds_across_the_antimeridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	for on_globe in ([?]bool{false, true}) {
		transform := sized(800, 600)
		defer transform_destroy(&transform)
		if on_globe {
			transform_set_projection(&transform, view_projection_vertical_perspective())
		}
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 180.0), zoom = 5.0})
		limit_bounds(t, &transform, ll(-10.0, 170.0), ll(10.0, 190.0))
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 185.0)})
		testkit.expect_abs_diff_eq(t, 185.0, unwrapped_longitude_of(&transform), epsilon = 1e-9)
		camera := transform_camera_options(&transform)
		transform_jump_to(&transform, &camera)
		testkit.expect_abs_diff_eq(t, 185.0, unwrapped_longitude_of(&transform), epsilon = 1e-9)
		if on_globe {
			transform_set_projection(&transform, view_projection_mercator())
			testkit.expect_abs_diff_eq(t, 185.0, unwrapped_longitude_of(&transform), epsilon = 1e-9)
		}
	}
}

// The globe returns the errors Mercator does for a NaN point, immediate or
// animated, and ignores a NaN anchor.
@(test)
camera__transform__tests__globe__nan_screen_coordinates_are_errors_on_the_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(ll(10.0, 10.0), 3.0)
	defer transform_destroy(&transform)
	nan := sc(math.nan_f64(), 0.0)
	_, err := transform_screen_coordinate_to_lat_lng(&transform, &nan, .Wrapped)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_Argument)
		testing.expectf(t, strings.has_suffix(err.message, "must not be NaN"), "%v", err.message)
	}
	before := center(&transform)
	_, err = transform_move_by(&transform, &nan, &Animation_Options{})
	testing.expect(t, err != nil)
	second := Animation_Options {
		duration = 1 * time.Second,
	}
	_, err = transform_move_by(&transform, &nan, &second)
	testing.expect(t, err != nil)
	_, err = transform_move_by(&transform, &Screen_Coordinate{math.INF_F64, 0.0}, &Animation_Options{})
	testing.expect(t, err != nil)
	testing.expect_value(t, center(&transform), before)
	// A NaN anchor is off the planet: the drag turns it around the center.
	_, err = transform_move_by_with_anchor(&transform, &Screen_Coordinate{10.0, 0.0}, nan, &Animation_Options{})
	testing.expect(t, err == nil)
	testing.expect(t, center(&transform) != before)
	before = center(&transform)
	transform_jump_to(&transform, &Camera_Options{anchor = nan, zoom = 2.0})
	testing.expect_value(t, zoom_of(&transform), 2.0)
	testing.expect_value(t, center(&transform), before)
}

// Before its first resize a globe map moves and answers as Mercator does.
@(test)
camera__transform__tests__globe__unsized_globe_moves_as_mercator :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := new_transform()
	defer transform_destroy(&transform)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	mercator := new_transform()
	defer transform_destroy(&mercator)
	point := sc(1.0, 1.0)
	location, err := transform_screen_coordinate_to_lat_lng(&transform, &point, .Wrapped)
	expected, expected_err := transform_screen_coordinate_to_lat_lng(&mercator, &point, .Wrapped)
	testing.expect(t, mln_style.error_equal(err, expected_err))
	testing.expect_value(t, location, expected)
	move(&transform, sc(10.0, 0.0))
	transform_jump_to(&transform, &Camera_Options{anchor = sc(5.0, 5.0), zoom = 2.0})
	testing.expect_value(t, zoom_of(&transform), 2.0)
}

@(test)
camera__transform__tests__globe__idle_free_camera_and_resize_sync_zoom_dependent_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		transform := sized(512, 512)
		defer transform_destroy(&transform)
		transform_set_projection(
			&transform,
			by_zoom(proc(env: rawptr, z: f64, allocator: runtime.Allocator) -> View_Projection {
					return view_projection_vertical_perspective() if z < 3.0 else view_projection_mercator()
				}),
		)
		transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 5.0})
		testing.expect(t, !view_is_globe(&transform.state.view))

		// Idle free-camera placement dropping below z = 3 must switch to globe
		// immediately without requiring a running track.
		free_camera := view_free_camera_options(&transform.state.view)
		free_camera.position = [3]f64{0.5, 0.5, 0.5}
		transform_set_free_camera_options(&transform, &free_camera)
		testing.expect(t, zoom_of(&transform) < 3.0)
		testing.expect(t, view_is_globe(&transform.state.view))
	}

	// Idle resize on a Mercator map that raises zoom across the boundary must
	// switch projection immediately without requiring a running track.
	transform := sized(256, 256)
	defer transform_destroy(&transform)
	transform_set_projection(
		&transform,
		by_zoom(proc(env: rawptr, z: f64, allocator: runtime.Allocator) -> View_Projection {
				return view_projection_mercator() if z < 0.5 else view_projection_vertical_perspective()
			}),
	)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 0.0})
	testing.expect(t, !view_is_globe(&transform.state.view))
	testing.expect(t, transform_resize(&transform, {256, 1024}) == nil)
	testing.expect(t, zoom_of(&transform) >= 0.5)
	testing.expect(t, view_is_globe(&transform.state.view))
}

// Panning on the globe at a fixed planet size keeps
// `view_meters_per_pixel_at` constant across latitudes—including at the pole
// where public Mercator zoom drops below 0—and matches what the globe
// projection actually draws on screen.
@(test)
camera__transform__tests__globe__meters_per_pixel_stays_constant_when_panning_to_the_poles_on_the_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := square_globe(ll(0.0, 0.0), 1.2)
	defer transform_destroy(&transform)
	null_island := ll(0.0, 0.0)
	equator_mpp := view_meters_per_pixel_at(&transform.state.view, &null_island)
	expected := VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS / radius_of(&transform)
	testkit.expect_relative_eq(t, expected, equator_mpp, max_relative = 1e-12)

	transform_jump_to(&transform, &Camera_Options{center = ll(90.0, 15.0)})
	view := &transform.state.view
	testing.expect(t, view_zoom(view) < 0.0)
	pole := view_center(view, .Wrapped)
	pole_mpp := view_meters_per_pixel_at(view, &pole)
	testkit.expect_relative_eq(t, equator_mpp, pole_mpp, max_relative = 1e-9)
	testkit.expect_relative_eq(t, equator_mpp, view_camera_context(view).meters_per_pixel, max_relative = 1e-9)

	// Off-center queries on the full globe report the same spherical scale,
	// without Mercator's cos(lat) distortion.
	on_the_equator := ll(0.0, 15.0)
	testkit.expect_relative_eq(t, equator_mpp, view_meters_per_pixel_at(view, &on_the_equator), max_relative = 1e-9)

	// Cross-check against the actual rendered globe projection at the pole.
	step_deg := 0.01
	p0 := view_lat_lng_to_screen_coordinate(view, &pole)
	beside := ll(pole.lat - step_deg, pole.lon)
	p1 := view_lat_lng_to_screen_coordinate(view, &beside)
	px_dist := support.hypot(p1.x - p0.x, p1.y - p0.y)
	ground_m := VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS * mln_style.deg2rad(step_deg)
	testkit.expect_relative_eq(t, ground_m / px_dist, pole_mpp, max_relative = 1e-5)
}

// Across a Mercator-to-globe transition at zooms both projections support,
// `view_meters_per_pixel_at` blends smoothly between flat Mercator and the
// sphere; at negative globe zooms during a transition it avoids clamping zoom
// to 0.
@(test)
camera__transform__tests__globe__meters_per_pixel_blends_across_the_globe_transition :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Free it with `view_destroy`.
	view_at :: proc(center_: mln_style.Lat_Lng, zoom, transition: f64) -> View {
		transform := sized(512, 512)
		defer transform_destroy(&transform)
		projection: View_Projection
		if transition == 0.0 {
			projection = view_projection_mercator()
		} else {
			projection = between(
				mln_style.map_projection_mercator(),
				mln_style.map_projection_vertical_perspective(),
				transition,
			)
		}
		transform_set_projection(&transform, projection)
		transform_jump_to(&transform, &Camera_Options{center = center_, zoom = zoom})
		return view_clone(&transform.state.view)
	}
	mpp_at :: proc(center_: mln_style.Lat_Lng, zoom, transition: f64, location: mln_style.Lat_Lng) -> f64 {
		location := location
		view := view_at(center_, zoom, transition)
		defer view_destroy(&view)
		return view_meters_per_pixel_at(&view, &location)
	}

	// Off-center at 60°N while centered at the equator: flat Mercator is half
	// the equator's scale, full globe is the sphere's uniform scale, and t = 0.5
	// lies strictly between them at the harmonic midpoint (linear in px/m).
	flat := mpp_at(ll(0.0, 0.0), 5.0, 0.0, ll(60.0, 0.0))
	mid := mpp_at(ll(0.0, 0.0), 5.0, 0.5, ll(60.0, 0.0))
	globe_ := mpp_at(ll(0.0, 0.0), 5.0, 1.0, ll(60.0, 0.0))
	testkit.expect_relative_eq(t, 2.0 / (1.0 / flat + 1.0 / globe_), mid, max_relative = 1e-9)
	testing.expect(t, flat < mid && mid < globe_)

	// Mid-transition at a pole with negative Mercator zoom (apparent zoom 0):
	// must stay close to the full-globe scale rather than clamping zoom to 0.
	perspective := view_projection_vertical_perspective()
	defer view_projection_destroy(&perspective)
	polar_zoom := f64(view_projection_zoom_for_apparent(&perspective, Apparent_Zoom(0.0), 89.0))
	testing.expect(t, polar_zoom < 0.0)
	polar_mid := mpp_at(ll(89.0, 0.0), polar_zoom, 0.5, ll(89.0, 0.0))
	polar_globe := mpp_at(ll(89.0, 0.0), polar_zoom, 1.0, ll(89.0, 0.0))
	testkit.expect_relative_eq(t, polar_globe, polar_mid, max_relative = 2e-3)
}
