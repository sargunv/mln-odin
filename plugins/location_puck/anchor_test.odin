#+test
#+private file
package mln_plugins_location_puck

import "core:fmt"
import "core:math"
import "core:slice"
import "core:testing"
import mln_engine "mln:engine"
import mln_plugin "mln:plugin_sdk"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Free the result with `mln_engine.transform_state_destroy`.
@(require_results)
camera :: proc(latitude, longitude, zoom: f64, globe: bool) -> mln_engine.Transform_State {
	state := mln_engine.transform_state_default()
	mln_engine.transform_state_set_size(&state, {512, 256})
	if globe {
		mln_engine.transform_state_set_projection(&state, mln_engine.view_projection_vertical_perspective())
	}
	center := unwrapped(latitude, longitude)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, zoom)
	return state
}

// A camera on the identity's coordinates measured on the Earth's
// sphere, an equirectangular projection. Free it with
// `mln_engine.transform_state_destroy`.
@(require_results)
equirectangular_camera :: proc(latitude, longitude, zoom: f64) -> mln_engine.Transform_State {
	state := mln_engine.transform_state_default()
	mln_engine.transform_state_set_size(&state, {512, 256})
	crs := mln_style.crs_identity()
	crs.distance_metric = mln_style.DISTANCE_METRIC_EARTH
	shared := support.arc_create(crs, mln_style.crs_destroy)
	mln_engine.transform_state_set_projection(
		&state,
		mln_engine.view_projection_single(mln_style.map_projection_from_crs(shared)),
	)
	center := unwrapped(latitude, longitude)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, zoom)
	return state
}

@(require_results)
unwrapped :: proc(latitude, longitude: f64) -> mln_style.Unwrapped_Lat_Lng {
	lat_lng, err := mln_style.unwrapped_lat_lng_make(latitude, longitude)
	fmt.assertf(err == nil, "invalid location: %v, %v", latitude, longitude)
	return lat_lng
}

// Free the result with `delete`.
@(require_results)
flat :: proc(view: ^mln_engine.View, at: mln_plugin.Lat_Lng) -> []Anchor {
	engine_view := mln_engine.engine_view_make(view)
	return anchors(
		&engine_view.view_backend,
		at,
		proc(_: mln_plugin.Draw_Tile_Id, _: [2]f64, height: f64) -> f64 {return height},
		0.0,
	)
}

@(require_results)
screen :: proc(view: ^mln_engine.View, at: mln_plugin.Lat_Lng) -> mln_engine.Screen_Coordinate {
	ll, err := mln_style.lat_lng_make(at.latitude, at.longitude)
	fmt.assertf(err == nil, "invalid location: %v", at)
	return mln_engine.view_lat_lng_to_screen_coordinate(view, &ll)
}

@(require_results)
shown_at :: proc(
	view: ^mln_engine.View,
	tile: mln_plugin.Draw_Tile_Id,
	point: [2]f64,
) -> (
	screen: mln_plugin.Screen_Point,
	ok: bool,
) {
	engine_view := mln_engine.engine_view_make(view)
	return to_screen(&engine_view.view_backend, tile, point, 0.0)
}

// `x` and `y` within `1e-6` pixels.
expect_shown_at :: proc(
	t: ^testing.T,
	expected: mln_engine.Screen_Coordinate,
	actual: mln_plugin.Screen_Point,
	ok: bool,
	loc := #caller_location,
) {
	if !testing.expect(t, ok, "the point does not show", loc = loc) {
		return
	}
	testkit.expect_abs_diff_eq(t, expected.x, actual.x, epsilon = 1e-6, loc = loc)
	testkit.expect_abs_diff_eq(t, expected.y, actual.y, epsilon = 1e-6, loc = loc)
}

@(test)
anchor__tests__an_anchor_just_west_of_the_antimeridian_lies_in_a_tile_of_the_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := camera(0.0, 179.0, 3.0, false)
	defer mln_engine.transform_state_destroy(&state)
	for longitude in ([?]f64{support.next_down(f64(180.0)), -540.0}) {
		at := mln_plugin.Lat_Lng{10.0, longitude}
		found := flat(&state.view, at)
		defer delete(found, context.allocator)
		testing.expectf(t, len(found) != 0, "%v", longitude)
		for anchor in found {
			testing.expectf(t, anchor.tile.canonical_x == 7, "%v: %v", longitude, anchor.tile.canonical_x)
			testing.expectf(t, anchor.point[0] == EXTENT, "%v: %v", longitude, anchor.point[0])
		}
	}
}

@(test)
anchor__tests__an_anchor_is_the_position_in_a_tile_of_the_views_integer_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := camera(10.0, 20.0, 3.5, false)
	defer mln_engine.transform_state_destroy(&state)
	view := &state.view
	found := flat(view, mln_plugin.Lat_Lng{12.0, 21.0})
	defer delete(found, context.allocator)
	wraps := make([dynamic]i32)
	defer delete(wraps)
	for anchor in found {
		append(&wraps, anchor.tile.wrap)
	}
	if !testing.expectf(t, slice.equal(wraps[:], []i32{-1, 0, 1}), "%v", wraps[:]) {
		return
	}
	for anchor in found {
		testing.expect_value(t, anchor.tile.canonical_z, 3)
		testing.expect_value(t, anchor.tile.canonical_x, 4)
		testing.expect_value(t, anchor.tile.canonical_y, 3)
		for v in anchor.point {
			testing.expectf(t, 0.0 <= v && v < EXTENT, "%v", anchor)
		}
		copy_ := mln_plugin.Lat_Lng{12.0, 21.0 + 360.0 * f64(anchor.tile.wrap)}
		expected := screen(view, copy_)
		expect_shown_at(t, expected, shown_at(view, anchor.tile, anchor.point))
	}
	expected := 8.0 * EXTENT / (mln_engine.M2PI * mln_style.EARTH_RADIUS_M * math.cos(math.to_radians(f64(12.0))))
	testkit.expect_abs_diff_eq(t, found[1].east[0], expected, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, found[1].north[1], -expected, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, found[1].distance, mln_engine.view_camera_to_center_distance(view), epsilon = 1.0)
	tile_units := f64(
		mln_plugin.tile_id_pixels_to_tile_units(
			mln_plugin.Tile_Id(found[1].tile),
			1.0,
			f32(mln_engine.view_zoom(view)),
		),
	)
	testkit.expect_abs_diff_eq(t, found[1].pixels_to_tile_units, tile_units, epsilon = 1e-4)
}

@(test)
anchor__tests__the_copy_across_the_antimeridian_anchors_beside_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	for globe in ([?]bool{false, true}) {
		state := camera(0.0, 179.0, 5.0, globe)
		defer mln_engine.transform_state_destroy(&state)
		view := &state.view
		found := flat(view, mln_plugin.Lat_Lng{0.0, -179.0})
		defer delete(found, context.allocator)
		beside := 0
		for anchor in found {
			point := shown_at(view, anchor.tile, anchor.point) or_continue
			if abs(point.x - 256.0) < 256.0 {
				beside += 1
			}
		}
		testing.expectf(t, beside == 1, "globe: %v: %v", globe, beside)
	}
}

@(test)
anchor__tests__the_globe_anchors_a_position_once_where_it_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := camera(0.0, 0.0, 1.0, true)
	defer mln_engine.transform_state_destroy(&state)
	view := &state.view
	found := flat(view, mln_plugin.Lat_Lng{30.0, 40.0})
	defer delete(found, context.allocator)
	if !testing.expect_value(t, len(found), 1) {
		return
	}
	expected := screen(view, mln_plugin.Lat_Lng{30.0, 40.0})
	expect_shown_at(t, expected, shown_at(view, found[0].tile, found[0].point))
	hidden := flat(view, mln_plugin.Lat_Lng{0.0, 180.0})
	defer delete(hidden, context.allocator)
	testing.expect_value(t, len(hidden), 0)
}

@(test)
anchor__tests__on_the_globe_a_logical_pixel_at_an_anchor_spans_one_on_the_screen_at_any_latitude :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := camera(0.0, 0.0, 3.0, true)
	defer mln_engine.transform_state_destroy(&state)
	view := &state.view
	for latitude in ([?]f64{0.0, 30.0, 50.0}) {
		found := flat(view, mln_plugin.Lat_Lng{latitude, 0.0})
		defer delete(found, context.allocator)
		if !testing.expectf(t, len(found) == 1, "%v: %v", latitude, len(found)) {
			return
		}
		anchor := found[0]
		pixels := 10.0 * anchor.distance / mln_engine.view_camera_to_center_distance(view)
		east := [2]f64{anchor.point[0] + pixels * anchor.pixels_to_tile_units, anchor.point[1]}
		from, from_shown := shown_at(view, anchor.tile, anchor.point)
		to, to_shown := shown_at(view, anchor.tile, east)
		if !testing.expect(t, from_shown && to_shown) {
			return
		}
		length := support.hypot(to.x - from.x, to.y - from.y)
		testkit.expect_abs_diff_eq(t, length, 10.0, epsilon = 0.1)
	}
}

@(test)
anchor__tests__in_a_registered_projection_a_position_anchors_once_where_the_projection_places_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	state := equirectangular_camera(20.0, 10.0, 2.0)
	defer mln_engine.transform_state_destroy(&state)
	view := &state.view
	{
		at := mln_plugin.Lat_Lng{22.5, 22.5}
		found := flat(view, at)
		defer delete(found, context.allocator)
		if !testing.expect_value(t, len(found), 1) {
			return
		}
		testing.expect_value(t, found[0].tile, mln_plugin.Draw_Tile_Id(mln_plugin.tile_id_unwrapped(0, 2, 2, 1)))
		testing.expect_value(t, found[0].point, [2]f64{4096.0, 4096.0})
		expected := screen(view, at)
		expect_shown_at(t, expected, shown_at(view, found[0].tile, found[0].point))
	}

	north := mln_plugin.Lat_Lng{88.0, 22.5}
	found := flat(view, north)
	defer delete(found, context.allocator)
	if !testing.expect_value(t, len(found), 1) {
		return
	}
	expected := screen(view, north)
	expect_shown_at(t, expected, shown_at(view, found[0].tile, found[0].point))
}

@(test)
anchor__tests__in_a_registered_projection_a_meter_spans_what_the_maps_meters_per_pixel_make_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := equirectangular_camera(20.0, 10.0, 2.0)
	defer mln_engine.transform_state_destroy(&state)
	found := flat(&state.view, mln_plugin.Lat_Lng{20.0, 10.0})
	defer delete(found, context.allocator)
	if !testing.expect_value(t, len(found), 1) {
		return
	}
	half_meridian := f64(math.PI) * f64(6_371_008.8)
	world_size := f64(512.0) * f64(4.0)
	east_meters_per_pixel := 16.0 / found[0].east[0]
	north_meters_per_pixel := 16.0 / -found[0].north[1]
	testkit.expect_relative_eq(
		t,
		east_meters_per_pixel,
		half_meridian * math.cos(math.to_radians(f64(20.0))) / world_size,
		max_relative = 1e-6,
	)
	testkit.expect_relative_eq(t, north_meters_per_pixel, half_meridian / world_size, max_relative = 1e-6)
}

@(test)
anchor__tests__in_a_registered_projection_a_meter_spans_finite_tile_units_at_the_highest_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := equirectangular_camera(60.0, 10.0, 2.0)
	defer mln_engine.transform_state_destroy(&state)
	limits := mln_engine.camera_limits_default()
	limits.max_zoom = mln_engine.MAX_ZOOM
	if !testing.expect(t, mln_engine.transform_state_set_limits(&state, limits) == nil) {
		return
	}
	center := unwrapped(60.0, 10.0)
	mln_engine.transform_state_set_lat_lng_zoom(&state, &center, 25.0)
	found := flat(&state.view, mln_plugin.Lat_Lng{60.0, 10.0})
	defer delete(found, context.allocator)
	if !testing.expect_value(t, len(found), 1) {
		return
	}
	half_parallel := f64(math.PI) * f64(6_371_008.8) * math.cos(math.to_radians(f64(60.0)))
	expected := support.powi(f64(2.0), 25) * EXTENT / half_parallel
	testkit.expect_relative_eq(t, found[0].east[0], expected, max_relative = 1e-6)
	testkit.expect_relative_eq(t, -found[0].north[1], expected * 0.5, max_relative = 1e-6)
}
