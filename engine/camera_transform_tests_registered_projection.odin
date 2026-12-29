#+test
#+private file
package mln_engine

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A transform in a registered projection: where it places the center, the
// tiles it covers, and its free camera.

// A transform of `width` by `height` pixels in `world`. Takes ownership of
// `world`.
transform_in :: proc(world: mln_style.World_Mapping, width, height: u32) -> Transform {
	transform := transform_make(.Height_Only)
	err := transform_resize(&transform, {width, height})
	fmt.assertf(err == nil, "%v by %v is no size", width, height)
	transform_set_projection(&transform, view_projection_planar(world))
	return transform
}

camera :: proc(lat, lng, zoom: f64) -> Camera_Options {
	return {center = ll(lat, lng), zoom = zoom}
}

// Returns memory from `allocator`; free it with `delete`.
cover :: proc(transform: ^Transform, z: u8, allocator := context.allocator) -> []Overscaled_Tile_ID {
	parameters := tile_cover_parameters_make(&transform.state.view)
	return tile_store_tile_cover(&parameters, z, mln_style.Range(u8){min = 0, max = 22}, nil, allocator)
}

bounded :: proc(transform: ^Transform, bounds: mln_style.Lat_Lng_Bounds) {
	limits := transform.state.limits
	limits.bounds = bounds
	fmt.assertf(transform_set_limits(transform, limits) == nil, "the bounds are refused")
}

// The latitude of the unwrapped center.
latitude_of :: proc(transform: ^Transform) -> f64 {
	return unwrapped_center(transform).lat
}

// The longitude of the unwrapped center.
longitude_of :: proc(transform: ^Transform) -> f64 {
	return unwrapped_center(transform).lon
}

zoom_of :: proc(transform: ^Transform) -> f64 {
	return view_zoom(&transform.state.view)
}

jump :: proc(transform: ^Transform, lat, lng, zoom: f64) {
	options := camera(lat, lng, zoom)
	transform_jump_to(transform, &options)
}

is_mercator :: proc(transform: ^Transform) -> bool {
	return mln_style.world_mapping_equal(view_world(&transform.state.view)^, mln_style.mercator)
}

zoom_delta :: proc(levels: f64) -> Camera_Delta {
	return {
		scale = libc.exp2(levels),
		animation = Animation_Options{duration = 200 * time.Millisecond},
		phase = .Begin,
	}
}

by_zoom :: proc(
	resolve: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection,
) -> Projection_Resolver {
	return Projection_Resolver_By_Zoom(support.arc_closure_from_proc(resolve))
}

// `resolve` gets a planar projection of `identity` as `env`.
by_zoom_with_planar :: proc(
	resolve: proc(env: rawptr, zoom: f64, allocator: runtime.Allocator) -> View_Projection,
) -> Projection_Resolver {
	return Projection_Resolver_By_Zoom(
		support.arc_closure_create(view_projection_planar(identity()), resolve, view_projection_destroy),
	)
}

// A closure of `crs` that captures nothing.
position_proc :: proc(
	call: proc(env: rawptr, position: [2]f64) -> [2]f64,
) -> support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
	return {call = call}
}

same :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
	return position
}

@(test)
camera__transform__tests__registered_projection__screen_bounds_use_the_projection_at_the_requested_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_make(.Screen)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_set_projection(
		&transform,
		by_zoom_with_planar(proc(env: rawptr, z: f64, allocator: runtime.Allocator) -> View_Projection {
				planar := (^View_Projection)(env)
				return view_projection_clone(planar, allocator) if z < 4.0 else view_projection_mercator()
			}),
	)
	jump(&transform, 0.0, 0.0, 5.0)
	bounded(&transform, mln_style.lat_lng_bounds_hull(ll(-30.0, -10.0), ll(30.0, 10.0)))
	testing.expect(t, is_mercator(&transform))

	jump(&transform, 5.0, 0.0, 3.5)
	testing.expect(t, !is_mercator(&transform))
	testing.expect_value(t, zoom_of(&transform), 3.5)
	testkit.expect_abs_diff_eq(t, 5.0, latitude_of(&transform), epsilon = 1e-9)

	// An animated zoom delta crosses the same projection boundary without being
	// stopped by Mercator's higher screen floor.
	jump(&transform, 5.0, 0.0, 5.0)
	testing.expect(t, is_mercator(&transform))
	start := mln_style.clock_now(nil)
	transform_set_frame_time(&transform, start)
	delta := zoom_delta(-1.5)
	_, err := transform_apply_camera_delta(&transform, &delta)
	testing.expect_value(t, err, Camera_Error.None)
	for ms := 16; ms <= 200; ms += 16 {
		transform_update_transitions(&transform, time.tick_add(start, time.Duration(ms) * time.Millisecond))
	}
	transform_update_transitions(&transform, time.tick_add(start, 200 * time.Millisecond))
	testing.expect(t, !is_mercator(&transform))
	testkit.expect_abs_diff_eq(t, 3.5, zoom_of(&transform), epsilon = 1e-9)
}

@(test)
camera__transform__tests__registered_projection__an_animated_zoom_delta_crosses_an_intermediate_high_floor_projection_band :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_set_projection(
		&transform,
		by_zoom(proc(env: rawptr, z: f64, allocator: runtime.Allocator) -> View_Projection {
				return view_projection_mercator() if z >= 4.0 && z < 4.1 else view_projection_vertical_perspective()
			}),
	)
	limits := transform.state.limits
	limits.min_zoom = 4.17
	testing.expect(t, transform_set_limits(&transform, limits) == nil)
	jump(&transform, 60.0, 0.0, 5.0)
	start := mln_style.clock_now(nil)
	transform_set_frame_time(&transform, start)
	delta := zoom_delta(-1.5)
	_, err := transform_apply_camera_delta(&transform, &delta)
	testing.expect_value(t, err, Camera_Error.None)
	for ms := 8; ms <= 200; ms += 8 {
		transform_update_transitions(&transform, time.tick_add(start, time.Duration(ms) * time.Millisecond))
	}
	testkit.expect_abs_diff_eq(t, 3.5, zoom_of(&transform), epsilon = 1e-6)
}

@(test)
camera__transform__tests__registered_projection__an_anchored_globe_zoom_does_not_replay_latitude_adjustment_at_the_same_timestamp :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	jump(&transform, 30.0, 0.0, 3.0)
	start := mln_style.clock_now(nil)
	transform_set_frame_time(&transform, start)
	delta := zoom_delta(1.5)
	delta.anchor = sc(100.0, 80.0)
	_, err := transform_apply_camera_delta(&transform, &delta)
	testing.expect_value(t, err, Camera_Error.None)
	mid := time.tick_add(start, 100 * time.Millisecond)
	transform_update_transitions(&transform, mid)
	zoom_first := zoom_of(&transform)
	transform_update_transitions(&transform, mid)
	testkit.expect_abs_diff_eq(t, zoom_first, zoom_of(&transform), epsilon = 1e-12)
}

@(test)
camera__transform__tests__registered_projection__a_projection_below_min_zoom_cannot_raise_the_screen_floor_or_replace_the_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_make(.Screen)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_set_projection(
		&transform,
		by_zoom_with_planar(proc(env: rawptr, z: f64, allocator: runtime.Allocator) -> View_Projection {
				planar := (^View_Projection)(env)
				return view_projection_mercator() if z < 3.0 else view_projection_clone(planar, allocator)
			}),
	)
	limits := transform.state.limits
	limits.min_zoom = 4.0
	limits.bounds = mln_style.lat_lng_bounds_hull(ll(-30.0, -10.0), ll(30.0, 10.0))
	testing.expect(t, transform_set_limits(&transform, limits) == nil)
	state := transform_state_clone(&transform.state)
	defer transform_state_destroy(&state)
	location, err := mln_style.unwrapped_lat_lng_make(5.0, 2.0)
	testing.expect(t, err == nil)
	transform_state_set_lat_lng_zoom(&state, &location, 2.0)
	jump(&transform, 5.0, 2.0, 2.0)
	for view in ([?]^View{&state.view, &transform.state.view}) {
		testing.expect_value(t, view_zoom(view), 4.0)
		center_ := view_center_unwrapped(view)
		testkit.expect_abs_diff_eq(t, center_.lat, 5.0, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, center_.lon, 2.0, epsilon = 1e-9)
	}
}

@(test)
camera__transform__tests__registered_projection__a_screen_floor_crossing_a_projection_boundary_uses_the_new_insets :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_make(.Screen)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	transform_set_projection(
		&transform,
		by_zoom_with_planar(proc(env: rawptr, z: f64, allocator: runtime.Allocator) -> View_Projection {
				planar := (^View_Projection)(env)
				return view_projection_clone(planar, allocator) if z < 3.0 else view_projection_mercator()
			}),
	)
	jump(&transform, 10.0, 0.0, 5.0)
	bounded(&transform, mln_style.lat_lng_bounds_hull(ll(-30.0, -10.0), ll(30.0, 10.0)))

	// The identity requires log2(180 / 20), which selects Mercator.
	// Its wider world needs another level to keep both edges in bounds.
	transform_jump_to(&transform, &Camera_Options{zoom = 2.0, anchor = sc(50.0, 50.0)})
	testing.expect(t, is_mercator(&transform))
	testkit.expect_abs_diff_eq(t, libc.log2(f64(18.0)), zoom_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 10.0, latitude_of(&transform), epsilon = 1e-9)
}

// The identity places the center in its square, where tile 1/1/0 spans
// lng 0..90 and lat 0..90 and fills the view at zoom 1. The cover holds
// the tiles that touch it too.
@(test)
camera__transform__tests__registered_projection__the_identity_places_the_center_in_its_square :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_in(identity(), 512, 512)
	defer transform_destroy(&transform)
	jump(&transform, 45.0, 45.0, 1.0)

	testing.expect_value(t, unwrapped_center(&transform), ll(45.0, 45.0))
	middle := ll(45.0, 45.0)
	pixel := transform_lat_lng_to_screen_coordinate(&transform, &middle)
	testkit.expect_abs_diff_eq(t, 256.0, pixel.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 256.0, pixel.y, epsilon = 1e-6)
	Corner :: struct {
		point:               Screen_Coordinate,
		latitude, longitude: f64,
	}
	for corner in ([?]Corner{{sc(0.0, 0.0), 90.0, 0.0}, {sc(512.0, 512.0), 0.0, 90.0}}) {
		point := corner.point
		location, err := transform_screen_coordinate_to_lat_lng(&transform, &point, .Unwrapped)
		testing.expect(t, err == nil)
		testkit.expect_abs_diff_eq(t, corner.latitude, location.lat, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, corner.longitude, location.lon, epsilon = 1e-6)
	}
	covered := cover(&transform, 1)
	defer delete(covered, context.allocator)
	slice.sort_by_cmp(covered, overscaled_tile_id_cmp)
	touching := [?]Overscaled_Tile_ID {
		overscaled_tile_id_from_zxy(1, 0, 0),
		overscaled_tile_id_from_zxy(1, 0, 1),
		overscaled_tile_id_from_zxy(1, 1, 0),
		overscaled_tile_id_from_zxy(1, 1, 1),
	}
	testing.expectf(t, slice.equal(touching[:], covered), "%v", covered)
}

@(test)
camera__transform__tests__registered_projection__default_limits_tilt_and_turn_the_camera_by_the_ground_it_shows__case_1_a_world_of_meters :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	default_limits_tilt_and_turn_the_camera_by_the_ground_it_shows(t, identity(), ll(0.0, 0.0), true)
}

@(test)
camera__transform__tests__registered_projection__default_limits_tilt_and_turn_the_camera_by_the_ground_it_shows__case_2_an_earth_sized_world :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	default_limits_tilt_and_turn_the_camera_by_the_ground_it_shows(
		t,
		mapping(north_polar_stereographic("test:polar")),
		ll(80.0, 0.0),
		false,
	)
}

// The default limits tilt and turn the camera by how much ground it
// shows, not by the size of the world: zoom 1 shows about a hundred meters
// of the identity's 180 m world, and a continent of a polar projection's.
// Takes ownership of `world`.
default_limits_tilt_and_turn_the_camera_by_the_ground_it_shows :: proc(
	t: ^testing.T,
	world: mln_style.World_Mapping,
	center_: mln_style.Lat_Lng,
	free_: bool,
) {
	transform := transform_in(world, 512, 512)
	defer transform_destroy(&transform)
	options := camera(center_.lat, center_.lon, 1.0)
	options.bearing = -15.0
	options.pitch = 48.0
	transform_jump_to(&transform, &options)

	pitch, bearing := 0.0, 0.0
	if free_ {
		pitch, bearing = 48.0, -15.0
	}
	view := &transform.state.view
	testkit.expect_abs_diff_eq(t, pitch, math.to_degrees(view_pitch(view)), epsilon = 0.1)
	testkit.expect_abs_diff_eq(t, bearing, math.to_degrees(view_bearing_rad(view)), epsilon = 1e-9)
}

// The identity keeps the center inside its square, past Mercator's
// latitude limit too, and leaves the zoom where Mercator would zoom in to
// fill the view.
@(test)
camera__transform__tests__registered_projection__the_identity_keeps_the_center_in_its_square_and_the_zoom_as_asked :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The size of the view, then the latitude, longitude and zoom asked for and
	// those the camera takes.
	Case :: struct {
		size:      u32,
		requested: [3]f64,
		expected:  [3]f64,
	}
	cases := [?]Case {
		{512, {0.0, 120.0, 2.0}, {0.0, 90.0, 2.0}},
		{512, {88.0, 10.0, 4.0}, {88.0, 10.0, 4.0}},
		{1024, {0.0, 0.0, 0.0}, {0.0, 0.0, 0.0}},
	}
	for c in cases {
		transform := transform_in(identity(), c.size, c.size)
		defer transform_destroy(&transform)
		jump(&transform, c.requested[0], c.requested[1], c.requested[2])
		center_ := unwrapped_center(&transform)
		testing.expectf(t, center_ == ll(c.expected[0], c.expected[1]), "%v: %v", c.requested, center_)
		testing.expectf(t, zoom_of(&transform) == c.expected[2], "%v: %v", c.requested, zoom_of(&transform))
	}
}

@(test)
camera__transform__tests__registered_projection__the_center_stays_across_a_projection_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_in(mln_style.World_Mapping{}, 512, 512)
	defer transform_destroy(&transform)
	jump(&transform, 30.0, 40.0, 3.0)
	transform_set_projection(&transform, view_projection_planar(identity()))

	testkit.expect_abs_diff_eq(t, 30.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 40.0, longitude_of(&transform), epsilon = 1e-9)

	transform_set_projection(&transform, view_projection_planar(mln_style.World_Mapping{}))
	testkit.expect_abs_diff_eq(t, 30.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 40.0, longitude_of(&transform), epsilon = 1e-9)
}

@(test)
camera__transform__tests__registered_projection__the_identity_keeps_the_center_inside_max_bounds :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_in(identity(), 512, 512)
	defer transform_destroy(&transform)
	bounded(&transform, mln_style.lat_lng_bounds_hull(ll(0.0, 0.0), ll(45.0, 45.0)))
	jump(&transform, 80.0, -60.0, 3.0)

	testkit.expect_abs_diff_eq(t, 45.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 0.0, longitude_of(&transform), epsilon = 1e-9)
}

// In a world that doesn't wrap, a longitude a turn away from the bounds is
// another place: an ease, as a jump does, takes a center outside them to
// the nearer edge rather than to a copy inside them.
@(test)
camera__transform__tests__registered_projection__bounds_in_a_world_that_doesnt_wrap_take_no_other_copy :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	for ease in ([?]bool{false, true}) {
		wide := crs("test:wide-bounds", position_proc(same), position_proc(same), {-360.0, 360.0}, 720.0)
		transform := transform_in(mapping(wide), 512, 512)
		defer transform_destroy(&transform)
		bounded(&transform, mln_style.lat_lng_bounds_hull(ll(0.0, -300.0), ll(45.0, 0.0)))
		jump(&transform, 20.0, -150.0, 3.0)
		target := camera(20.0, 100.0, 3.0)
		if ease {
			transform_ease_to(&transform, &target, &Animation_Options{})
		} else {
			transform_jump_to(&transform, &target)
		}
		testkit.expect_abs_diff_eq(t, 0.0, longitude_of(&transform), epsilon = 1e-9)
	}
}

@(test)
camera__transform__tests__registered_projection__max_bounds_without_a_place_in_the_square_keep_the_center_anywhere_in_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// The identity, with no place for a location south of the equator.
	north := crs("test:north", position_proc(proc(env: rawptr, position: [2]f64) -> [2]f64 {
			return {math.nan_f64(), math.nan_f64()} if position[1] < 0.0 else position
		}), position_proc(same), {-90.0, 90.0}, 180.0)
	transform := transform_in(mapping(north), 512, 512)
	defer transform_destroy(&transform)
	bounded(&transform, mln_style.lat_lng_bounds_hull(ll(-60.0, -30.0), ll(-30.0, 30.0)))
	jump(&transform, 45.0, 45.0, 2.0)

	view := &transform.state.view
	testing.expect(t, abs(view_x(view)) < math.INF_F64 && abs(view_y(view)) < math.INF_F64)
	testkit.expect_abs_diff_eq(t, 45.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 45.0, longitude_of(&transform), epsilon = 1e-9)
}

// A count of batches behind a lock.
Shared_Batches :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	batches:   u64, // guarded by mutex
}

// The identity, which counts its batches behind a lock, so that it isn't
// unwind safe.
Counting_Identity :: struct {
	crs_converter: mln_style.Crs_Converter,
	batches:       ^Shared_Batches, // Strong.
	allocator:     runtime.Allocator, // the box's allocator
}

@(rodata)
counting_identity_vtable := mln_style.Crs_Converter_VTable {
	forward = counting_identity_forward,
	inverse = counting_identity_inverse,
	destroy = counting_identity_destroy,
}

counting_identity_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	positions: []mln_style.Crs_Point,
) {
	self := container_of(converter, Counting_Identity, "crs_converter")
	if sync.guard(&self.batches.mutex) {
		self.batches.batches += 1
	}
	for i in 0 ..< min(len(positions), len(coords)) {
		positions[i] = mln_style.Crs_Point{coords[i].longitude, coords[i].latitude}
	}
}

counting_identity_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	positions: []mln_style.Crs_Point,
	coords: []mln_style.Crs_Lat_Lng,
) {
	self := container_of(converter, Counting_Identity, "crs_converter")
	if sync.guard(&self.batches.mutex) {
		self.batches.batches += 1
	}
	for i in 0 ..< min(len(coords), len(positions)) {
		coords[i] = mln_style.Crs_Lat_Lng{positions[i].y, positions[i].x}
	}
}

// Releases the count and frees the converter.
counting_identity_destroy :: proc(converter: ^mln_style.Crs_Converter) {
	self := container_of(converter, Counting_Identity, "crs_converter")
	support.arc_release(self.batches)
	free(self, self.allocator)
}

@(test)
camera__transform__tests__registered_projection__a_converter_that_isnt_unwind_safe_places_the_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	batches := support.arc_create(Shared_Batches{})
	defer support.arc_release(batches)
	converter := new_clone(
		Counting_Identity {
			crs_converter = {vtable = &counting_identity_vtable},
			batches = support.arc_clone(batches),
			allocator = context.allocator,
		},
	)
	counting_ := mln_style.crs_make(
		"test:counting",
		&converter.crs_converter,
		mln_style.Tile_Matrix_Set{mln_style.Crs_Point{-90.0, 90.0}, 180.0},
		{-90.0, 90.0},
	)
	transform := transform_in(mapping(counting_), 512, 512)
	defer transform_destroy(&transform)
	jump(&transform, 45.0, 45.0, 1.0)

	testkit.expect_abs_diff_eq(t, 45.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 45.0, longitude_of(&transform), epsilon = 1e-9)
	sync.guard(&batches.mutex)
	testing.expect(t, batches.batches > 0)
}

@(test)
camera__transform__tests__registered_projection__the_identity_covers_its_square_without_world_copies :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_in(identity(), 1024, 1024)
	defer transform_destroy(&transform)
	jump(&transform, 0.0, 0.0, 0.0)

	// The view is twice as wide as the square: Mercator would add the world
	// copies on both sides.
	covered := cover(&transform, 0)
	defer delete(covered, context.allocator)
	testing.expectf(t, slice.equal(covered, []Overscaled_Tile_ID{overscaled_tile_id_from_zxy(0, 0, 0)}), "%v", covered)
}

// The cover over terrain sorts its tiles by their distance from the center.
@(test)
camera__transform__tests__registered_projection__the_cover_over_terrain_is_nearest_first_to_a_center_without_a_location_of_its_own :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_in(mapping(disc("test:disc")), 512, 512)
	defer transform_destroy(&transform)
	// 72 N, 72 W is the place 0.1, 0.1 of the square, outside the disc where
	// the inverse has answers: its location is the nearest answer, on the
	// disc's edge at 0.146, 0.146.
	jump(&transform, 72.0, -72.0, 3.0)

	// The view sees four tiles, the first the one under the center, as at a
	// center with a location of its own.
	parameters := tile_cover_parameters_make(&transform.state.view)
	ranges := elevation_ranges_default()
	defer elevation_ranges_destroy(&ranges)
	covered := terrain_tile_cover(&parameters, 3, mln_style.Range(u8){min = 0, max = 22}, nil, &ranges)
	defer delete(covered, context.allocator)
	if testing.expectf(t, len(covered) == 4, "%v", covered) {
		testing.expect_value(t, covered[0], overscaled_tile_id_from_zxy(3, 0, 0))
		testing.expect_value(t, covered[3], overscaled_tile_id_from_zxy(3, 1, 1))
	}
}

@(test)
camera__transform__tests__registered_projection__a_flight_goes_past_the_antimeridian_without_wrapping :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	wide := crs("test:wide", position_proc(same), position_proc(same), {-360.0, 360.0}, 720.0)
	transform := transform_in(mapping(wide), 512, 512)
	defer transform_destroy(&transform)
	jump(&transform, 0.0, 170.0, 4.0)

	start := start_clock(&transform)
	target := Camera_Options {
		center = ll(0.0, 200.0),
	}
	animation := Animation_Options {
		duration = 1 * time.Second,
	}
	transform_fly_to(&transform, &target, &animation, false)
	transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
	// Halfway, eastward: a wrapping world would have taken the target as
	// -160 and gone the other way around.
	testing.expectf(t, longitude_of(&transform) > 170.0, "%v", unwrapped_center(&transform))
	transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	testkit.expect_abs_diff_eq(t, 200.0, longitude_of(&transform), epsilon = 1e-9)
}

@(test)
camera__transform__tests__registered_projection__a_center_inside_the_max_bounds_of_a_polar_cap_stays :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_in(mapping(north_polar_stereographic("test:polar-cap")), 512, 512)
	defer transform_destroy(&transform)
	bounded(&transform, mln_style.lat_lng_bounds_hull(ll(60.0, -180.0), ll(90.0, 180.0)))
	jump(&transform, 70.0, 45.0, 3.0)

	// The corners of the cap are the pole and a point on its edge; the cap's
	// world box keeps the center where it is.
	testkit.expect_abs_diff_eq(t, 70.0, latitude_of(&transform), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 45.0, longitude_of(&transform), epsilon = 1e-6)
}

@(test)
camera__transform__tests__registered_projection__the_cover_stays_as_the_center_crosses_the_antimeridian :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_in(mapping(polar_stereographic("test:polar-antimeridian")), 512, 512)
	defer transform_destroy(&transform)
	// In temp memory.
	cover_at :: proc(transform: ^Transform, lat, lng: f64) -> []Overscaled_Tile_ID {
		jump(transform, lat, lng, 2.0)
		tiles := cover(transform, 2, context.temp_allocator)
		slice.sort_by_cmp(tiles, overscaled_tile_id_cmp)
		return tiles
	}

	// The world doesn't wrap, so 179.9 E and 179.9 W at 72 N are a few
	// hundred meters apart and see the same four tiles.
	east := cover_at(&transform, 72.0, 179.9)
	testing.expect_value(t, len(east), 4)
	west := cover_at(&transform, 72.0, -179.9)
	testing.expectf(t, slice.equal(east, west), "%v is not %v", west, east)
}

@(test)
camera__transform__tests__registered_projection__the_view_stays_inside_a_polar_cap_in_screen_mode :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_in(mapping(north_polar_stereographic("test:polar-screen")), 512, 512)
	defer transform_destroy(&transform)
	polar_cap := mln_style.lat_lng_bounds_hull(ll(60.0, -180.0), ll(90.0, 180.0))
	bounded(&transform, polar_cap)
	limits := transform.state.limits
	limits.constrain_mode = .Screen
	testing.expect(t, transform_set_limits(&transform, limits) == nil)
	target := camera(61.0, 0.0, 3.0)
	transform_ease_to(&transform, &target, &Animation_Options{})

	// At 61 N the bottom of the view would reach past the cap's world box, so
	// the center moves toward the pole until the bottom of the view is on the
	// box's edge.
	testing.expectf(t, latitude_of(&transform) > 61.0, "%v", unwrapped_center(&transform))
	testkit.expect_abs_diff_eq(t, 0.0, longitude_of(&transform), epsilon = 1e-6)
	world := view_world(&transform.state.view)
	world_box := mln_style.world_mapping_lng_lat_box_to_world_box(world, &polar_cap)
	bottom, err := transform_screen_coordinate_to_lat_lng(&transform, &Screen_Coordinate{256.0, 512.0}, .Unwrapped)
	testing.expect(t, err == nil)
	testkit.expect_abs_diff_eq(
		t,
		world_box.max.y,
		mln_style.world_mapping_world_from_lat_lng(world, &bottom).y,
		epsilon = 1e-6,
	)
}

// The free camera position, in the world square of `transform`'s
// projection, of `location` at `altitude` meters.
world_position :: proc(transform: ^Transform, location: mln_style.Lat_Lng, altitude: f64) -> [3]f64 {
	location := location
	world := view_world(&transform.state.view)
	place := mln_style.world_mapping_world_from_lat_lng(world, &location)
	return {place.x, place.y, altitude / mln_style.world_mapping_height_meters_per_world_unit(world, &location)}
}

// The location and the altitude in meters of the free camera position
// `position` in the world square of `transform`'s projection.
location_at :: proc(transform: ^Transform, position: [3]f64) -> (location: mln_style.Lat_Lng, altitude: f64) {
	world := view_world(&transform.state.view)
	place := position.xy
	err: mln_style.Error
	location, err = mln_style.world_mapping_lat_lng_from_world(world, &place)
	fmt.assertf(err == nil, "%v has no location", position)
	return location, position.z * mln_style.world_mapping_height_meters_per_world_unit(world, &location)
}

free_camera_position :: proc(t: ^testing.T, transform: ^Transform, loc := #caller_location) -> [3]f64 {
	position, ok := view_free_camera_options(&transform.state.view).position.?
	testing.expect(t, ok, "the camera has no position", loc = loc)
	return position
}

// A free camera's position on a map in a registered projection is in the
// projection's world square, its height in the projection's meters per world
// unit: a camera placed at a lat/lng and an altitude there sets the center,
// zoom and angles that put it there, and each view's camera converts back to
// the view.
@(test)
camera__transform__tests__registered_projection__a_free_camera_in_a_registered_projection_is_in_its_world_square :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	angles :: proc(t: ^testing.T, transform: ^Transform, loc := #caller_location) -> (bearing, pitch: f64) {
		options := transform_camera_options(transform)
		has_bearing, has_pitch: bool
		bearing, has_bearing = options.bearing.?
		pitch, has_pitch = options.pitch.?
		testing.expect(t, has_bearing && has_pitch, loc = loc)
		return bearing, pitch
	}
	transform := transform_in(mapping(polar_stereographic("test:polar")), 256, 256)
	defer transform_destroy(&transform)
	testing.expect(t, transform_set_limits(&transform, camera_limits_fixed()) == nil)
	transform_jump_to(&transform, &Camera_Options{bearing = 30.0, pitch = 40.0})
	placed := Free_Camera_Options {
		position    = world_position(&transform, ll(75.0, 20.0), 600_000.0),
		orientation = view_free_camera_options(&transform.state.view).orientation,
	}
	transform_set_free_camera_options(&transform, &placed)
	placed_bearing, placed_pitch := angles(t, &transform)
	testkit.expect_abs_diff_eq(t, 73.931_949_836_939_65, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 36.691_498_217_875_11, longitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 3.005_859_525_185_552, zoom_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 30.0, placed_bearing, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 40.0, placed_pitch, epsilon = 1e-9)
	placed_location, placed_altitude := location_at(&transform, free_camera_position(t, &transform))
	testkit.expect_abs_diff_eq(t, 75.0, placed_location.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 20.0, placed_location.lon, epsilon = 1e-9)
	testkit.expect_relative_eq(t, 600_000.0, placed_altitude, max_relative = 1e-9)

	// Each view's camera, and the center back from it.
	Case :: struct {
		view:               Camera_Options,
		zoom:               f64, // that of `view`
		bearing, pitch:     f64,
		location:           mln_style.Lat_Lng,
		altitude:           f64,
		center_from_camera: mln_style.Lat_Lng,
	}
	cases := [?]Case {
		{
			camera(75.0, 20.0, 5.0),
			5.0,
			30.0,
			40.0,
			ll(75.055_752_438_524_25, 15.550_080_695_737_407),
			150_610.465_872_736_04,
			ll(75.0, 19.999_999_999_999_986),
		},
		{
			camera(88.0, 100.0, 6.0),
			6.0,
			-60.0,
			50.0,
			ll(87.825_283_649_943_29, 81.368_661_280_613_5),
			63_188.593_182_625_57,
			ll(88.0, 99.999_999_999_999_94),
		},
		{camera(90.0, 0.0, 3.0), 3.0, 0.0, 0.0, ll(90.0, 135.0), 786_432.0, ll(90.0, 135.0)},
	}
	for c in cases {
		view := c.view
		view.bearing = c.bearing
		view.pitch = c.pitch
		transform_jump_to(&transform, &view)
		free_camera := view_free_camera_options(&transform.state.view)
		position, has_position := free_camera.position.?
		testing.expect(t, has_position)
		testkit.expect_relative_eq(
			t,
			world_position(&transform, c.location, c.altitude),
			position,
			max_relative = 1e-9,
		)

		away := camera(70.0, -45.0, 2.0)
		away.bearing = 0.0
		away.pitch = 0.0
		transform_jump_to(&transform, &away)
		transform_set_free_camera_options(&transform, &free_camera)
		back_bearing, back_pitch := angles(t, &transform)
		testkit.expect_abs_diff_eq(t, c.center_from_camera.lat, latitude_of(&transform), epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, c.center_from_camera.lon, longitude_of(&transform), epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, c.zoom, zoom_of(&transform), epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, c.bearing, back_bearing, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, c.pitch, back_pitch, epsilon = 1e-9)
		again := view_free_camera_options(&transform.state.view)
		testkit.expect_relative_eq(t, position, free_camera_position(t, &transform), max_relative = 1e-9)
		orientation, has_orientation := free_camera.orientation.?
		again_orientation, again_has_orientation := again.orientation.?
		testing.expect(t, has_orientation && again_has_orientation)
		testkit.expect_abs_diff_eq(t, orientation, again_orientation, epsilon = 1e-9)
	}
}

// An unpitched free camera stands over the center's location.
@(test)
camera__transform__tests__registered_projection__the_identity_puts_an_unpitched_free_camera_above_the_center :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := transform_in(identity(), 512, 512)
	defer transform_destroy(&transform)
	jump(&transform, 20.0, 10.0, 3.0)

	under, _ := location_at(&transform, free_camera_position(t, &transform))
	testkit.expect_abs_diff_eq(t, 20.0, under.lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 10.0, under.lon, epsilon = 1e-9)
}

// A wrapping CRS of EPSG:4326's axes, whose valid bounds are the world's half
// of its square. Free it with `mln_style.crs_destroy`.
wrapping_crs :: proc(name: string) -> mln_style.Crs {
	crs_ := crs(name, position_proc(same), position_proc(same), {-180.0, 90.0}, 360.0)
	crs_.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-180.0, -90.0}, mln_style.Crs_Point{180.0, 90.0}}
	crs_.wraps = true
	return crs_
}

@(test)
camera__transform__tests__registered_projection__unwrapped_visible_bounds_keep_world_copies_on_wrapping_registered_projection :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// 768px wide at zoom 0 is 1.5 worlds wide, spanning -270°..+270° around 0°.
	transform := transform_in(mapping(wrapping_crs("test:4326-bounds")), 768, 256)
	defer transform_destroy(&transform)
	jump(&transform, 0.0, 0.0, 0.0)
	bounds, err := lat_lng_bounds_for_transform(&transform, true)
	testing.expect(t, err == nil)
	testkit.expect_abs_diff_eq(t, bounds.sw.lon, -270.0, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, bounds.ne.lon, 270.0, epsilon = 1e-4)
}

@(test)
camera__transform__tests__registered_projection__wrapping_registered_projection_constrains_height_and_antimeridian_screen_bounds :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world := mapping(wrapping_crs("test:4326-constraints"))

	// `Constrain_Mode.Height_Only` fills the 512px viewport with the 0.5-height
	// valid band (zoom >= 1) and keeps the vertical center inset inside the band
	// rather than at the pole.
	transform := transform_in(mln_style.world_mapping_clone(&world), 512, 512)
	defer transform_destroy(&transform)
	jump(&transform, 80.0, 0.0, 0.0)
	testkit.expect_abs_diff_eq(t, zoom_of(&transform), 1.0, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, latitude_of(&transform), 0.0, epsilon = 1e-6)

	// `Constrain_Mode.Screen` preserves antimeridian-crossing bounds without
	// clipping X to [0, 1].
	screen := transform_in(world, 256, 256)
	defer transform_destroy(&screen)
	limits := screen.state.limits
	limits.constrain_mode = .Screen
	limits.bounds = mln_style.lat_lng_bounds_hull(ll(-45.0, 170.0), ll(45.0, 190.0))
	testing.expect(t, transform_set_limits(&screen, limits) == nil)
	jump(&screen, 0.0, 180.0, 6.0)
	testkit.expect_abs_diff_eq(t, longitude_of(&screen), 180.0, epsilon = 1e-6)
}
