#+test
#+private file
package mln_engine

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// Where the flat map draws a location and which location a point shows:
// world copies, the viewport's padding, anchors, moves, tile matrices and the Mercator
// transform's answers.

@(test)
camera__transform__tests__conversions__the_integer_zoom_is_the_zoom_rounded_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1, 1)
	defer transform_destroy(&transform)
	Case :: struct {
		zoom:    f64,
		integer: u8,
	}
	cases := [?]Case{{0.0, 0}, {0.5, 0}, {0.99, 0}, {1.0, 1}, {7.25, 7}, {19.99, 19}, {20.0, 20}}
	for c in cases {
		transform_jump_to(&transform, &Camera_Options{zoom = c.zoom})
		integer := view_integer_zoom(&transform.state.view)
		testing.expectf(t, c.integer == integer, "%v: %v is not %v", c.zoom, integer, c.integer)
	}
}

// A 1000 by 1000 map pitched to look north across a street's width of
// ground, so that the ground a little south of the center is behind the
// camera.
pitched_north :: proc() -> Transform {
	transform := sized(1000, 1000)
	transform_jump_to(&transform, &Camera_Options{center = ll(38.0, -77.0), zoom = 18.0, pitch = 60.0})
	return transform
}

projected :: proc(transform: ^Transform, location: mln_style.Lat_Lng) -> Projected_Location {
	location := location
	return pixel_for_lat_lng(&transform.state.view, nil, &location)
}

@(test)
camera__transform__tests__conversions__a_location_behind_a_pitched_camera_has_no_screen_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := pitched_north()
	defer transform_destroy(&transform)
	ahead := projected(&transform, ll(38.0005, -77.0))
	testing.expectf(t, ahead.camera_distance > 1.0, "%v", ahead)
	expect_present(t, projected_location_screen_point(&ahead), ahead.point)

	behind := projected(&transform, ll(37.99, -77.0))
	testing.expectf(t, behind.camera_distance < 0.0, "%v", behind)
	expect_absent(t, projected_location_screen_point(&behind))
}

// The camera looks north, so a location to its southwest is down and to the
// left of the middle of the screen, where its mirror image is up and to the
// right.
@(test)
camera__transform__tests__conversions__the_direction_to_a_location_behind_the_camera_points_away_from_its_mirror_image :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := pitched_north()
	defer transform_destroy(&transform)
	middle := sc(500.0, 500.0)
	southwest := projected(&transform, ll(37.99, -77.01))
	testing.expectf(t, southwest.camera_distance < 0.0, "%v", southwest)
	testing.expectf(t, southwest.point.x > middle.x && southwest.point.y < middle.y, "%v", southwest)
	direction, has_direction := projected_location_direction_from(&southwest, &middle)
	testing.expect(t, has_direction)
	testing.expectf(t, direction.x < 0.0 && direction.y > 0.0, "%v", direction)
	testkit.expect_relative_eq(t, 1.0, f64(support.hypot(direction.x, direction.y)), max_relative = 1e-12)

	due_south := projected(&transform, ll(37.99, -77.0))
	south, has_south := projected_location_direction_from(&due_south, &middle)
	testing.expect(t, has_south)
	testkit.expect_abs_diff_eq(t, 0.0, south.x, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 1.0, south.y, epsilon = 1e-9)
}

// Walking south from beside the center to behind the camera, the direction
// to the walker never jumps, though their point leaves the top of the
// screen's plane and returns from its bottom.
@(test)
camera__transform__tests__conversions__the_direction_to_a_location_turns_smoothly_as_it_passes_behind_the_camera :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := pitched_north()
	defer transform_destroy(&transform)
	middle := sc(500.0, 500.0)
	walk: [201]Projected_Location
	for &location, step in walk {
		location = projected(&transform, ll(38.0 - f64(step) * 1e-4, -77.002))
	}
	testing.expect(t, walk[0].camera_distance > 0.0 && walk[200].camera_distance < 0.0)
	for i in 0 ..< len(walk) - 1 {
		pair := walk[i:i + 2]
		from, has_from := projected_location_direction_from(&pair[0], &middle)
		to, has_to := projected_location_direction_from(&pair[1], &middle)
		testing.expect(t, has_from && has_to)
		testing.expectf(t, from.x * to.x + from.y * to.y > 0.99, "%v", pair)
	}
}

@(test)
camera__transform__tests__conversions__a_location_that_draws_at_the_anchor_or_in_no_view_has_no_direction :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := pitched_north()
	defer transform_destroy(&transform)
	center_ := projected(&transform, ll(38.0, -77.0))
	expect_absent(t, projected_location_direction_from(&center_, &center_.point))

	unsized := new_transform()
	defer transform_destroy(&unsized)
	nowhere := projected(&unsized, ll(38.0, -77.0))
	testing.expect_value(t, nowhere.point, sc(0.0, 0.0))
	testing.expect_value(t, nowhere.camera_distance, 0.0)
	testing.expect_value(t, nowhere.occluded, false)
	expect_absent(t, projected_location_screen_point(&nowhere))
	expect_absent(t, projected_location_direction_from(&nowhere, &Screen_Coordinate{1.0, 1.0}))
}

@(test)
camera__transform__tests__conversions__the_center_is_at_a_camera_distance_of_one__case_1_overhead :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_center_is_at_a_camera_distance_of_one(t, false, 0.0)
}

@(test)
camera__transform__tests__conversions__the_center_is_at_a_camera_distance_of_one__case_2_pitched :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_center_is_at_a_camera_distance_of_one(t, false, 60.0)
}

@(test)
camera__transform__tests__conversions__the_center_is_at_a_camera_distance_of_one__case_3_globe :: proc(t: ^testing.T) {
	testkit.begin(t)
	the_center_is_at_a_camera_distance_of_one(t, true, 0.0)
}

@(test)
camera__transform__tests__conversions__the_center_is_at_a_camera_distance_of_one__case_4_pitched_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	the_center_is_at_a_camera_distance_of_one(t, true, 45.0)
}

// The camera's distance to a location is in units of its distance to the
// center, whatever the size, zoom, pitch, padding or projection.
the_center_is_at_a_camera_distance_of_one :: proc(t: ^testing.T, on_globe: bool, pitch: f64) {
	center_ := ll(38.0, -77.0)
	transform := globe(center_, 3.0, 30.0, pitch) if on_globe else sized(1000, 600)
	defer transform_destroy(&transform)
	for zoom in ([?]f64{3.0, 12.0}) {
		transform_jump_to(&transform, &Camera_Options{center = center_, zoom = zoom, pitch = pitch, bearing = 30.0})
		testkit.expect_relative_eq(t, 1.0, projected(&transform, center_).camera_distance, max_relative = 1e-9)
		padding := insets(100.0, 0.0, 0.0, 50.0)
		transform_set_padding(&transform, &padding, .Center)
		testkit.expect_relative_eq(t, 1.0, projected(&transform, center_).camera_distance, max_relative = 1e-9)
		no_padding := insets(0.0, 0.0, 0.0, 0.0)
		transform_set_padding(&transform, &no_padding, .Center)
	}
}

@(test)
camera__transform__tests__conversions__the_globe_occludes_a_location_on_its_far_side :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := square_globe(ll(0.0, 0.0), 2.0)
	defer transform_destroy(&transform)
	near := projected(&transform, ll(10.0, 10.0))
	testing.expect(t, !near.occluded)
	expect_present(t, projected_location_screen_point(&near), near.point)

	far := projected(&transform, ll(10.0, 170.0))
	testing.expectf(t, far.occluded && far.camera_distance > 1.0, "%v", far)
	expect_absent(t, projected_location_screen_point(&far))
}

// A location on another world copy converts to the screen and back on that
// copy.
@(test)
camera__transform__tests__conversions__a_location_keeps_its_world_copy_through_the_screen :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(38.0, -77.0), zoom = 10.0, pitch = 51.57})
	view := &transform.state.view
	for longitude in ([?]f64{-77.0, 283.0, -437.0}) {
		location := ll(38.0, longitude)
		point := view_lat_lng_to_screen_coordinate(view, &location)
		back, err := view_screen_coordinate_to_lat_lng(view, &point, .Unwrapped)
		testing.expect(t, err == nil)
		testkit.expect_abs_diff_eq(t, 38.0, back.lat, epsilon = 1e-8)
		testkit.expect_abs_diff_eq(t, longitude, back.lon, epsilon = 1e-8)
	}
	middle, err := view_screen_coordinate_to_lat_lng(view, &Screen_Coordinate{500.0, 500.0}, .Unwrapped)
	testing.expect(t, err == nil)
	testkit.expect_abs_diff_eq(t, 38.0, middle.lat, epsilon = 1e-8)
	testkit.expect_abs_diff_eq(t, -77.0, middle.lon, epsilon = 1e-8)
}

// The copy of a location nearest the center: across the antimeridian from
// it, and in the center's own world when bounds keep the center past the
// antimeridian.
@(test)
camera__transform__tests__conversions__the_copy_of_a_location_near_the_center_is_the_nearest :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, -10.0), zoom = 4.0})
	// The longitude, then that of the copy near the center.
	for copies in ([?][2]f64{{179.0, -181.0}, {170.0, 170.0}}) {
		location := ll(0.0, copies[0])
		testkit.expect_abs_diff_eq(
			t,
			copies[1],
			view_lat_lng_near_center(&transform.state.view, &location).lon,
			epsilon = 1e-9,
		)
	}

	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.bounds = mln_style.lat_lng_bounds_hull(ll(-10.0, 170.0), ll(10.0, 190.0))
	})
	testing.expect(t, err == nil)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 181.0)})
	testkit.expect_abs_diff_eq(t, 181.0, unwrapped_center(&transform).lon, epsilon = 1e-9)
	for copies in ([?][2]f64{{179.0, 179.0}, {-179.8, 180.2}, {-10.0, 350.0}}) {
		location := ll(0.0, copies[0])
		testkit.expect_abs_diff_eq(
			t,
			copies[1],
			view_lat_lng_near_center(&transform.state.view, &location).lon,
			epsilon = 1e-9,
		)
	}
}

// With the center across the antimeridian from a location, the location
// draws a world away, and its copy nearest the center draws beside it;
// both convert back to the location. The center keeps the world copy it is
// given, so the location draws beside the same center a world west.
@(test)
camera__transform__tests__conversions__a_location_across_the_antimeridian_draws_a_world_away :: proc(t: ^testing.T) {
	testkit.begin(t)
	san_francisco := ll(37.7833, -122.4167)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 1.0})
	pixel := transform_lat_lng_to_screen_coordinate(&transform, &san_francisco)
	testkit.expect_relative_eq(t, 151.792_494_371_764_32, pixel.x, max_relative = 1e-7)
	testkit.expect_relative_eq(t, 383.767_207_825_276_6, pixel.y, max_relative = 1e-7)

	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 179.0)})
	longest := transform_lat_lng_to_screen_coordinate(&transform, &san_francisco)
	testkit.expect_relative_eq(t, -357.363_066_164_128_16, longest.x, max_relative = 1e-7)
	testkit.expect_ulps_eq(t, pixel.y, longest.y)
	nearest := mln_style.lat_lng_wrapped(san_francisco)
	mln_style.lat_lng_unwrap_for_shortest_path(&nearest, center(&transform))
	shortest := transform_lat_lng_to_screen_coordinate(&transform, &nearest)
	testkit.expect_relative_eq(t, 666.636_943_852_191_7, shortest.x, max_relative = 1e-7)
	testkit.expect_ulps_eq(t, pixel.y, shortest.y)

	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, -181.0)})
	testkit.expect_relative_eq(
		t,
		shortest.x,
		transform_lat_lng_to_screen_coordinate(&transform, &san_francisco).x,
		max_relative = 1e-7,
	)

	waikiri := ll(-16.9310, 179.9787)
	transform_jump_to(&transform, &Camera_Options{center = ll(waikiri.lat, -179.9787), zoom = 10.0})
	longest = transform_lat_lng_to_screen_coordinate(&transform, &waikiri)
	testkit.expect_relative_eq(t, 524_725.964_381_082_3, longest.x, max_relative = 1e-7)
	nearest = mln_style.lat_lng_wrapped(waikiri)
	mln_style.lat_lng_unwrap_for_shortest_path(&nearest, center(&transform))
	testkit.expect_relative_eq(
		t,
		437.959_252_726_483_44,
		transform_lat_lng_to_screen_coordinate(&transform, &nearest).x,
		max_relative = 1e-7,
	)
	back, err := transform_screen_coordinate_to_lat_lng(&transform, &longest, .Wrapped)
	testing.expect(t, err == nil)
	testkit.expect_abs_diff_eq(t, waikiri.lat, back.lat, epsilon = 1e-4)
	testkit.expect_abs_diff_eq(t, waikiri.lon, back.lon, epsilon = 1e-4)
}

@(test)
camera__transform__tests__conversions__a_zoom_around_a_point_across_the_antimeridian_keeps_the_centers_world_copy__case_1_unbounded :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_zoom_around_a_point_across_the_antimeridian_keeps_the_centers_world_copy(t, nil)
}

@(test)
camera__transform__tests__conversions__a_zoom_around_a_point_across_the_antimeridian_keeps_the_centers_world_copy__case_2_bounded :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_zoom_around_a_point_across_the_antimeridian_keeps_the_centers_world_copy(
		t,
		mln_style.lat_lng_bounds_hull(ll(-10.0, 170.0), ll(10.0, 190.0)),
	)
}

// A zoom around a point across the antimeridian moves the center past it,
// in the world copy the center was in, with or without bounds across the
// antimeridian.
a_zoom_around_a_point_across_the_antimeridian_keeps_the_centers_world_copy :: proc(
	t: ^testing.T,
	bounds: Maybe(mln_style.Lat_Lng_Bounds),
) {
	bounds := bounds
	transform := sized(256, 256)
	defer transform_destroy(&transform)
	if bounds != nil {
		err := limit(&transform, proc(limits: ^Camera_Limits, data: ^Maybe(mln_style.Lat_Lng_Bounds)) {
				limits.bounds = data^
			}, &bounds)
		testing.expect(t, err == nil)
	}
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 179.9), zoom = 5.0})
	transform_jump_to(&transform, &Camera_Options{zoom = 6.0, anchor = sc(230.0, 128.0)})
	longitude := unwrapped_center(&transform).lon
	testing.expectf(t, 180.0 < longitude && longitude < 182.0, "%v", longitude)
}

@(test)
camera__transform__tests__conversions__a_jump_around_an_anchor_holds_the_location_under_it__case_1_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_jump_around_an_anchor_holds_the_location_under_it(t, Camera_Options{zoom = 5.5})
}

@(test)
camera__transform__tests__conversions__a_jump_around_an_anchor_holds_the_location_under_it__case_2_bearing :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_jump_around_an_anchor_holds_the_location_under_it(t, Camera_Options{bearing = 45.0})
}

@(test)
camera__transform__tests__conversions__a_jump_around_an_anchor_holds_the_location_under_it__case_3_pitch :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_jump_around_an_anchor_holds_the_location_under_it(t, Camera_Options{pitch = 20.0})
}

// A change around an anchor applies the change and holds the location under
// the anchor; the same change without one keeps the center.
a_jump_around_an_anchor_holds_the_location_under_it :: proc(t: ^testing.T, change: Camera_Options) {
	change := change
	anchor := sc(150.0, 150.0)
	start :: proc() -> Transform {
		transform := sized(1000, 1000)
		transform_jump_to(&transform, &Camera_Options{center = ll(10.0, -100.0), zoom = 10.0})
		return transform
	}
	centered := start()
	defer transform_destroy(&centered)
	transform_jump_to(&centered, &change)
	testkit.expect_abs_diff_eq(t, 10.0, center(&centered).lat, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, -100.0, center(&centered).lon, epsilon = 1e-9)

	anchored := start()
	defer transform_destroy(&anchored)
	location, err := transform_screen_coordinate_to_lat_lng(&anchored, &anchor, .Unwrapped)
	testing.expect(t, err == nil)
	anchored_change := change
	anchored_change.anchor = anchor
	transform_jump_to(&anchored, &anchored_change)
	point := transform_lat_lng_to_screen_coordinate(&anchored, &location)
	testkit.expect_abs_diff_eq(t, anchor.x, point.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, anchor.y, point.y, epsilon = 1e-6)

	for transform in ([?]^Transform{&centered, &anchored}) {
		options := transform_camera_options(transform)
		zoom, has_zoom := options.zoom.?
		bearing, has_bearing := options.bearing.?
		pitch, has_pitch := options.pitch.?
		testing.expect(t, has_zoom && has_bearing && has_pitch)
		testkit.expect_abs_diff_eq(t, change.zoom.? or_else 10.0, zoom, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, change.bearing.? or_else 0.0, bearing, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, change.pitch.? or_else 0.0, pitch, epsilon = 1e-9)
	}
}

// The location `transform` shows at `pixel`.
shown_at :: proc(transform: ^Transform, pixel: Screen_Coordinate) -> mln_style.Lat_Lng {
	pixel := pixel
	location, err := transform_screen_coordinate_to_lat_lng(transform, &pixel, .Unwrapped)
	fmt.assertf(err == nil, "%v shows no location", pixel)
	return location
}

assert_same_place :: proc(t: ^testing.T, expected, actual: mln_style.Lat_Lng, loc := #caller_location) {
	testkit.expect_abs_diff_eq(t, expected.lat, actual.lat, epsilon = 1e-10, loc = loc)
	testkit.expect_abs_diff_eq(t, expected.lon, actual.lon, epsilon = 1e-10, loc = loc)
}

@(test)
camera__transform__tests__conversions__a_padding_change_keeps_the_center_by_default__case_1_perspective :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_keeps_the_center_by_default(t, Camera_Projection_Perspective{})
}

@(test)
camera__transform__tests__conversions__a_padding_change_keeps_the_center_by_default__case_2_oblique :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_keeps_the_center_by_default(t, camera_projection_oblique(0.4, -0.75))
}

// By default, a change of the viewport's padding keeps the center, which
// moves to the new focal point, and the picture moves with it, in both
// perspective and oblique views.
a_padding_change_keeps_the_center_by_default :: proc(t: ^testing.T, camera_projection: Camera_Projection) {
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_set_camera_projection(&transform, camera_projection)
	target := ll(10.0, -100.0)
	transform_jump_to(&transform, &Camera_Options{center = target, zoom = 10.0})
	middle, upper := shown_at(&transform, sc(500.0, 500.0)), shown_at(&transform, sc(500.0, 250.0))

	padding := insets(500.0, 0.0, 0.0, 0.0)
	transform_set_padding(&transform, &padding, Padding_Keep{})
	testkit.expect_ulps_eq(t, 10.0, center(&transform).lat)
	testkit.expect_ulps_eq(t, -100.0, center(&transform).lon)
	drawn := transform_lat_lng_to_screen_coordinate(&transform, &target)
	testkit.expect_abs_diff_eq(t, 500.0, drawn.x, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 750.0, drawn.y, epsilon = 1e-9)
	assert_same_place(t, middle, shown_at(&transform, sc(500.0, 750.0)))
	assert_same_place(t, upper, shown_at(&transform, sc(500.0, 500.0)))
}

@(test)
camera__transform__tests__conversions__a_padding_change_that_keeps_the_picture_moves_nothing_on_screen__case_1_north_up :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_that_keeps_the_picture_moves_nothing_on_screen(t, 0.0)
}

@(test)
camera__transform__tests__conversions__a_padding_change_that_keeps_the_picture_moves_nothing_on_screen__case_2_turned :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_that_keeps_the_picture_moves_nothing_on_screen(t, 30.0)
}

// A change of the viewport's padding that keeps the picture moves nothing
// on the screen of an unpitched flat map: the location at the new focal
// point becomes the center.
a_padding_change_that_keeps_the_picture_moves_nothing_on_screen :: proc(t: ^testing.T, bearing: f64) {
	transform := sized(1000, 800)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(10.0, -100.0), zoom = 10.0, bearing = bearing})
	padding := insets(0.0, 100.0, 0.0, 0.0)
	transform_set_padding(&transform, &padding, .Center)
	pixels := [?]Screen_Coordinate{sc(550.0, 400.0), sc(120.0, 700.0), sc(900.0, 60.0)}
	before: [len(pixels)]mln_style.Lat_Lng
	for pixel, i in pixels {
		before[i] = shown_at(&transform, pixel)
	}
	focal := sc(200.0 + 0.5 * 600.0, 100.0 + 0.5 * 400.0)
	at_focal_point := shown_at(&transform, focal)

	padding = insets(100.0, 200.0, 300.0, 200.0)
	transform_set_padding(&transform, &padding, .Picture)
	assert_same_place(t, at_focal_point, unwrapped_center(&transform))
	for pixel, i in pixels {
		assert_same_place(t, before[i], shown_at(&transform, pixel))
	}
}

@(test)
camera__transform__tests__conversions__a_pitched_padding_change_that_keeps_the_picture_keeps_the_location_at_the_new_focal_point__case_1_flat :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_pitched_padding_change_that_keeps_the_picture_keeps_the_location_at_the_new_focal_point(t, sized(800, 600), 10.0)
}

@(test)
camera__transform__tests__conversions__a_pitched_padding_change_that_keeps_the_picture_keeps_the_location_at_the_new_focal_point__case_2_globe :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_pitched_padding_change_that_keeps_the_picture_keeps_the_location_at_the_new_focal_point(
		t,
		globe(ll(0.0, 0.0), 0.0, 0.0, 0.0),
		5.0,
	)
}

// A change of the viewport's padding that keeps the picture of a pitched
// view, flat or on the globe, makes the location drawn at the new focal
// point the center, and it stays where it drew. Takes ownership of
// `transform`.
a_pitched_padding_change_that_keeps_the_picture_keeps_the_location_at_the_new_focal_point :: proc(
	t: ^testing.T,
	transform: Transform,
	zoom: f64,
) {
	transform := transform
	defer transform_destroy(&transform)
	transform_jump_to(
		&transform,
		&Camera_Options{center = ll(10.0, -100.0), zoom = zoom, bearing = 30.0, pitch = 50.0},
	)
	focal := sc(200.0 + 0.5 * 400.0, 100.0 + 0.5 * 200.0)
	at_focal_point := shown_at(&transform, focal)

	padding := insets(100.0, 200.0, 300.0, 200.0)
	transform_set_padding(&transform, &padding, .Picture)
	assert_same_place(t, at_focal_point, unwrapped_center(&transform))
	drawn := transform_lat_lng_to_screen_coordinate(&transform, &at_focal_point)
	testkit.expect_abs_diff_eq(t, focal.x, drawn.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, focal.y, drawn.y, epsilon = 1e-6)
}

@(test)
camera__transform__tests__conversions__a_padding_change_that_keeps_the_picture_keeps_the_center_where_the_focal_point_shows_no_location__case_1_sky :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_that_keeps_the_picture_keeps_the_center_where_the_focal_point_shows_no_location(
		t,
		sized(800, 600),
		12.0,
		85.0,
	)
}

@(test)
camera__transform__tests__conversions__a_padding_change_that_keeps_the_picture_keeps_the_center_where_the_focal_point_shows_no_location__case_2_space :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	a_padding_change_that_keeps_the_picture_keeps_the_center_where_the_focal_point_shows_no_location(
		t,
		globe(ll(0.0, 0.0), 0.0, 0.0, 0.0),
		0.0,
		0.0,
	)
}

// A change of the viewport's padding that keeps the picture keeps the
// center where the new focal point, 10 pixels from the top of the view,
// shows no location: in the sky above a pitched map, and in the space
// around the globe. Takes ownership of `transform`.
a_padding_change_that_keeps_the_picture_keeps_the_center_where_the_focal_point_shows_no_location :: proc(
	t: ^testing.T,
	transform: Transform,
	zoom: f64,
	pitch: f64,
) {
	transform := transform
	defer transform_destroy(&transform)
	err := limit(&transform, proc(limits: ^Camera_Limits) {
		limits.max_pitch = f64(85.0)
	})
	testing.expect(t, err == nil)
	camera := Camera_Options {
		center = ll(10.0, 20.0),
		zoom   = zoom,
		pitch  = pitch,
	}
	transform_jump_to(&transform, &camera)
	before := unwrapped_center(&transform)
	padding := insets(0.0, 0.0, 580.0, 0.0)

	transform_set_padding(&transform, &padding, .Picture)
	testing.expect_value(t, padding, view_padding(&transform.state.view))
	testing.expect_value(t, before, unwrapped_center(&transform))
}

// A viewport padding with an inset that is negative or not finite leaves
// the padding as it was.
@(test)
camera__transform__tests__conversions__an_invalid_padding_is_ignored :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	padding := insets(0.0, 0.0, 200.0, 0.0)
	transform_set_padding(&transform, &padding, .Center)

	not_finite := insets(math.nan_f64(), 0.0, 0.0, 0.0)
	transform_set_padding(&transform, &not_finite, .Center)
	testing.expect_value(t, padding, view_padding(&transform.state.view))
	negative := insets(0.0, -10.0, 0.0, 0.0)
	transform_set_padding(&transform, &negative, .Picture)
	testing.expect_value(t, padding, view_padding(&transform.state.view))
}

// A move by an offset brings the location that offset from the middle to
// it, step after step.
@(test)
camera__transform__tests__conversions__a_move_brings_the_location_at_its_offset_to_the_middle :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 10.0})
	for step in 0 ..< 20 {
		x := 100.0 if step % 2 != 0 else -100.0
		y := 100.0 if step % 10 != 0 else -100.0
		location, err := transform_screen_coordinate_to_lat_lng(
			&transform,
			&Screen_Coordinate{500.0 - x, 500.0 - y},
			.Wrapped,
		)
		testing.expect(t, err == nil)
		_, move_err := transform_move_by(&transform, &Screen_Coordinate{x, y}, &Animation_Options{})
		testing.expect(t, move_err == nil)
		testkit.expect_abs_diff_eq(t, location.lat, center(&transform).lat, epsilon = 1e-8)
		testkit.expect_abs_diff_eq(t, location.lon, center(&transform).lon, epsilon = 1e-8)
	}
}

// On a pitched map an offset toward the horizon moves the center on, at
// least as far as a shorter one, however large, but stops short of the
// horizon instead of reversing.
@(test)
camera__transform__tests__conversions__a_large_move_toward_the_horizon_stops_short_of_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	start := Camera_Options {
		center = ll(0.0, 0.0),
		zoom   = 10.0,
		pitch  = 60.0,
	}
	moved :: proc(t: ^testing.T, transform: ^Transform, start: ^Camera_Options, offset: f64) -> f64 {
		transform_jump_to(transform, start)
		_, err := transform_move_by(transform, &Screen_Coordinate{0.0, offset}, &Animation_Options{})
		testing.expect(t, err == nil)
		return center(transform).lat
	}
	moderate := moved(t, &transform, &start, 300.0)
	fling := moved(t, &transform, &start, 100_000.0)
	testing.expectf(t, moderate > 0.0, "%v", moderate)
	testing.expectf(t, fling >= moderate, "%v %v", fling, moderate)
	testing.expectf(t, fling < mln_style.LATITUDE_MAX, "%v", fling)
}

// A point without a location is an error, and a move to it changes
// nothing; an anchor without one is ignored.
@(test)
camera__transform__tests__conversions__a_nan_point_has_no_location :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(1000, 1000)
	defer transform_destroy(&transform)
	nan := sc(math.nan_f64(), 500.0)
	_, err := transform_screen_coordinate_to_lat_lng(&transform, &nan, .Wrapped)
	if testing.expect(t, err != nil) {
		testing.expect_value(t, err.kind, mln_style.Error_Kind.Invalid_Argument)
		testing.expectf(t, strings.has_suffix(err.message, "NaN, NaN"), "%v", err.message)
	}
	before := center(&transform)
	_, move_err := transform_move_by(&transform, &nan, &Animation_Options{})
	testing.expect(t, move_err != nil)
	testing.expect_value(t, before, center(&transform))
	transform_jump_to(&transform, &Camera_Options{anchor = nan, zoom = 2.0})
	testing.expect_value(t, 2.0, view_zoom(&transform.state.view))
	testing.expect_value(t, before, center(&transform))
}

// On Mercator a move across the antimeridian during a gesture keeps the
// center on the world copy it moved to, and the camera reports that copy,
// which draws in the middle of the view.
@(test)
camera__transform__tests__conversions__a_gestures_camera_reports_the_world_copy_it_moved_to :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(800, 600)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 179.0), zoom = 5.0})
	degree := f64(512.0) * f64(32.0) / f64(360.0)
	transform_set_gesture_in_progress(&transform, true)
	start := start_clock(&transform)
	animation := Animation_Options {
		duration = 10 * time.Second,
	}
	_, err := transform_move_by(&transform, &Screen_Coordinate{-2.0 * degree, 0.0}, &animation)
	testing.expect(t, err == nil)
	run_to_end(&transform, start)
	testkit.expect_abs_diff_eq(t, 181.0, unwrapped_center(&transform).lon, epsilon = 1e-6)
	reported, has_center := transform_camera_options(&transform).center.?
	testing.expect(t, has_center)
	testkit.expect_abs_diff_eq(t, unwrapped_center(&transform).lon, reported.lon, epsilon = 1e-9)
	point := transform_lat_lng_to_screen_coordinate(&transform, &reported)
	testkit.expect_abs_diff_eq(t, 400.0, point.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 300.0, point.y, epsilon = 1e-6)
}

// A tile's matrix takes its corners to their world pixels, its world copy
// included, and the projection data draws it through the projection
// matrix, with the tile's place in the world square.
@(test)
camera__transform__tests__conversions__a_tiles_matrix_places_it_in_the_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(
		&transform,
		&Camera_Options{center = ll(10.0, 20.0), zoom = 5.0, pitch = 20.0, bearing = 30.0, roll = 15.0},
	)
	view := &transform.state.view
	world_size_ := world_size(view_scale(view))
	extent := f64(mln_style.EXTENT)
	tile_ids := [?]Unwrapped_Tile_ID {
		unwrapped_tile_id_make(0, 0, 0),
		unwrapped_tile_id_make(3, 5, 2),
		unwrapped_tile_id_make(14, 16000, 8000),
		Unwrapped_Tile_ID{-1, mln_style.canonical_tile_id_make(2, 1, 1)},
	}
	for tile_id in tile_ids {
		tiles := f64(u32(1) << tile_id.canonical.z)
		x := f64(tile_id.canonical.x) + f64(tile_id.wrap) * tiles
		y := f64(tile_id.canonical.y)
		matrix_ := view_tile_matrix(view, tile_id)
		// The corner in tile units, then its place in tiles.
		for corners in ([?][3]f64{{0.0, x, y}, {extent, x + 1.0, y + 1.0}}) {
			corner, cx, cy := corners[0], corners[1], corners[2]
			world := glam.d_mat4_transform_point3(matrix_, {corner, corner, 0.0})
			testkit.expect_relative_eq(t, cx / tiles * world_size_, world.x, max_relative = 1e-12)
			testkit.expect_relative_eq(t, cy / tiles * world_size_, world.y, max_relative = 1e-12)
		}

		data := view_projection_data(view, tile_id)
		testing.expect_value(t, glam.d_mat4_mul_mat4(view_projection_matrix(view), matrix_), data.main_matrix)
		testing.expect_value(t, data.main_matrix, data.fallback_matrix)
		aligned := view_projection_matrix_with(view, 1.0, true)
		testing.expect_value(
			t,
			glam.d_mat4_mul_mat4(aligned, matrix_),
			view_projection_data_with(view, tile_id, &aligned).main_matrix,
		)
		testing.expect_value(t, f64(tile_id.canonical.x) / tiles, data.tile_mercator_coords[0])
		testing.expect_value(t, y / tiles, data.tile_mercator_coords[1])
		testing.expect_value(t, 1.0 / tiles / extent, data.tile_mercator_coords[2])
		testing.expect_value(t, 1.0 / tiles / extent, data.tile_mercator_coords[3])
		testing.expect_value(t, {}, data.clipping_plane)
		testing.expect_value(t, 0.0, data.projection_transition)
	}
}

// On Mercator the tile projector draws a point where the tile's projection
// data does, nothing is occluded, and sizes need no correction.
@(test)
camera__transform__tests__conversions__the_mercator_tile_projector_draws_through_the_tile_matrix :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	transform := sized(512, 512)
	defer transform_destroy(&transform)
	transform_jump_to(&transform, &Camera_Options{center = ll(0.0, 0.0), zoom = 1.0, bearing = 30.0, pitch = 20.0})
	view := &transform.state.view
	testing.expect(t, !view_is_globe(view))

	// The bottom-right corner of tile 1/0/0 is lat 0, lng 0: the map center.
	tile_id := unwrapped_tile_id_make(1, 0, 0)
	projector := tile_projector_make(view, tile_id)
	corner := [2]f64{f64(mln_style.EXTENT), f64(mln_style.EXTENT)}
	pos := glam.d_mat4_mul_vec4(view_projection_data(view, tile_id).main_matrix, {corner.x, corner.y, 0.0, 1.0})
	projected_ := tile_projector_project(&projector, &corner, 0.0)
	testkit.expect_abs_diff_eq(t, pos.x / pos.w, projected_.point.x, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, pos.y / pos.w, projected_.point.y, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 0.0, projected_.point.x, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 0.0, projected_.point.y, epsilon = 1e-6)
	testkit.expect_ulps_eq(t, pos.w, projected_.signed_distance_from_camera)
	testing.expect(t, !projected_.occluded)
	testing.expect(t, !tile_projector_project(&projector, &{0.0, 0.0}, 0.0).occluded)
	testkit.expect_ulps_eq(t, 1.0, tile_projector_map_aligned_scale(&projector))
	testkit.expect_ulps_eq(t, 1.0, tile_projector_map_aligned_scale_at(&projector, &{100.0, 100.0}))
	testkit.expect_ulps_eq(t, 1.0, projection_pixel_scale(view_projection(view), view))
}

// The name of what the transform answers, and the answer.
Mercator_Answers_Result :: struct {
	label:  string, // In temp memory.
	answer: f64,
}

// The answers of the Mercator transform on three cameras, each labeled by
// its camera and what it answers, for
// `camera__transform__tests__conversions__mercator_keeps_its_answers`. In temp
// memory.
mercator_answers :: proc() -> []Mercator_Answers_Result {
	Labeled_Camera :: struct {
		name:      string,
		size:      mln_style.Size,
		center_ll: mln_style.Lat_Lng,
		zoom:      f64,
		bearing:   f64,
		pitch:     f64,
		padding:   Edge_Insets,
	}
	cameras := [?]Labeled_Camera {
		{"San Francisco", {512, 512}, ll(37.7749, -122.4194), 12.5, 30.0, 45.0, Edge_Insets{}},
		{"Sydney", {800, 600}, ll(-33.8688, 151.2093), 3.2, -110.0, 0.0, insets(10.0, 20.0, 30.0, 40.0)},
		{"Arctic", {1024, 768}, ll(79.5, 170.25), 1.7, 10.0, 60.0, Edge_Insets{}},
	}
	Answers :: struct {
		answers: [dynamic]Mercator_Answers_Result,
		name:    string,
	}
	add :: proc(answers: ^Answers, label: string, value: f64) {
		append(&answers.answers, Mercator_Answers_Result{fmt.tprintf("%s %s", answers.name, label), value})
	}
	answers := Answers {
		answers = make([dynamic]Mercator_Answers_Result, context.temp_allocator),
	}
	for &camera in cameras {
		answers.name = camera.name
		size, center_ll, zoom := camera.size, camera.center_ll, camera.zoom
		center_latitude := center_ll.lat
		center_longitude := center_ll.lon
		transform := new_transform()
		defer transform_destroy(&transform)
		fmt.assertf(transform_set_limits(&transform, camera_limits_fixed()) == nil, "the fixed limits don't fit")
		fmt.assertf(transform_resize(&transform, size) == nil, "%v is no size", size)
		transform_set_padding(&transform, &camera.padding, .Center)
		options := Camera_Options {
			center  = center_ll,
			zoom    = zoom,
			bearing = camera.bearing,
			pitch   = camera.pitch,
		}
		transform_jump_to(&transform, &options)
		state := transform_state_clone(&transform.state)
		defer transform_state_destroy(&state)
		view := &state.view
		add(&answers, "center latitude", view_center(view, .Unwrapped).lat)
		add(&answers, "center longitude", view_center(view, .Unwrapped).lon)
		position, has_position := view_free_camera_options(view).position.?
		fmt.assertf(has_position, "the camera has no position")
		add(&answers, "camera x", position.x)
		add(&answers, "camera y", position.y)
		add(&answers, "camera z", position.z)
		near_center := ll(center_latitude + 0.001, center_longitude - 0.002)
		screen := view_lat_lng_to_screen_coordinate(view, &near_center)
		add(&answers, "screen x", screen.x)
		add(&answers, "screen y", screen.y)
		at_screen, err := view_screen_coordinate_to_lat_lng(
			view,
			&Screen_Coordinate{50.0, f64(size.height) - 60.0},
			.Unwrapped,
		)
		fmt.assertf(err == nil, "the point has no location")
		add(&answers, "at screen latitude", at_screen.lat)
		add(&answers, "at screen longitude", at_screen.lon)
		add(&answers, "max pitch scale factor", view_max_pitch_scale_factor(view))

		moved := transform_state_clone(&state)
		defer transform_state_destroy(&moved)
		moved_location := ll(center_latitude + 0.01, center_longitude + 0.02)
		moved_err := transform_state_move_lat_lng(
			&moved,
			&moved_location,
			&Screen_Coordinate{100.0, f64(size.height) - 150.0},
		)
		fmt.assertf(moved_err == nil, "the location can't move there")
		moved_center := view_center(&moved.view, .Unwrapped)
		add(&answers, "moved latitude", moved_center.lat)
		add(&answers, "moved longitude", moved_center.lon)

		from_camera := transform_state_clone(&state)
		defer transform_state_destroy(&from_camera)
		free_camera := view_free_camera_options(view)
		transform_state_set_free_camera_options(&from_camera, &free_camera)
		from_camera_view := &from_camera.view
		from_camera_center := view_center(from_camera_view, .Unwrapped)
		add(&answers, "from camera latitude", from_camera_center.lat)
		add(&answers, "from camera longitude", from_camera_center.lon)
		add(&answers, "from camera zoom", view_zoom(from_camera_view))

		target := Camera_Options {
			center  = ll(center_latitude + 2.0, center_longitude - 3.0),
			zoom    = zoom + 1.5,
			bearing = camera.bearing + 20.0,
			pitch   = 10.0,
		}
		second := Animation_Options {
			duration = 1 * time.Second,
		}
		start := start_clock(&transform)
		transform_ease_to(&transform, &target, &second)
		transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
		eased_center := view_center(&transform.state.view, .Unwrapped)
		add(&answers, "eased latitude", eased_center.lat)
		add(&answers, "eased longitude", eased_center.lon)
		add(&answers, "eased zoom", view_zoom(&transform.state.view))
		transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))

		transform_jump_to(&transform, &options)
		start = time.tick_add(start, 10 * time.Second)
		clock := transform_frame_clock(&transform)
		defer transform_frame_clock_destroy(&clock)
		transform_frame_clock_hold(&clock, start)
		transform_fly_to(&transform, &target, &second, false)
		transform_update_transitions(&transform, time.tick_add(start, 500 * time.Millisecond))
		flown_center := view_center(&transform.state.view, .Unwrapped)
		add(&answers, "flown latitude", flown_center.lat)
		add(&answers, "flown longitude", flown_center.lon)
		add(&answers, "flown zoom", view_zoom(&transform.state.view))
		transform_update_transitions(&transform, time.tick_add(start, 1 * time.Second))
	}
	return answers.answers[:]
}

// The Mercator transform's answers on three cameras: its center, free
// camera, conversions, moves, and an ease's and a flight's middle. The
// tolerances take in libm and fused multiply-add differences between
// platforms, not a change to the math: an answer that goes through the
// screen passes through the projection matrix or its inverse, which
// magnifies them 1e3 to 1e4 times.
@(test)
camera__transform__tests__conversions__mercator_keeps_its_answers :: proc(t: ^testing.T) {
	testkit.begin(t)
	MERCATOR :: f64(1e-12)
	THROUGH_SCREEN :: f64(1e-10)
	// The max pitch scale factor is up to 1.5e-8 off on these cameras.
	MAX_PITCH_SCALE_FACTOR :: f64(2e-8)
	Expected :: struct {
		label:    string,
		value:    f64,
		relative: f64,
	}
	expected := [?]Expected {
		{"San Francisco center latitude", 37.7749, MERCATOR},
		{"San Francisco center longitude", -122.4194, MERCATOR},
		{"San Francisco camera x", 0.159_854_558_376_736_15, MERCATOR},
		{"San Francisco camera y", 0.386_679_510_709_237_56, MERCATOR},
		{"San Francisco camera z", 0.000_183_105_468_75, MERCATOR},
		{"San Francisco screen x", 236.533_398_455_225_52, THROUGH_SCREEN},
		{"San Francisco screen y", 255.443_174_204_506_14, THROUGH_SCREEN},
		{"San Francisco at screen latitude", 37.764_423_616_805_36, THROUGH_SCREEN},
		{"San Francisco at screen longitude", -122.450_054_415_613_64, THROUGH_SCREEN},
		{"San Francisco max pitch scale factor", 1.5, MAX_PITCH_SCALE_FACTOR},
		{"San Francisco moved latitude", 37.789_268_353_564_324, THROUGH_SCREEN},
		{"San Francisco moved longitude", -122.376_995_417_827_84, THROUGH_SCREEN},
		{"San Francisco from camera latitude", 37.7749, MERCATOR},
		{"San Francisco from camera longitude", -122.4194, MERCATOR},
		{"San Francisco from camera zoom", 12.5, MERCATOR},
		{"San Francisco eased latitude", 39.700_872_193_482_97, MERCATOR},
		{"San Francisco eased longitude", -125.306_835_595_921_81, MERCATOR},
		{"San Francisco eased zoom", 13.734_648_613_495_04, MERCATOR},
		{"San Francisco flown latitude", 39.774_242_507_916_44, MERCATOR},
		{"San Francisco flown longitude", -125.418_399_705_294_96, MERCATOR},
		{"San Francisco flown zoom", 11.258_193_199_328_915, MERCATOR},
		{"Sydney center latitude", -33.868_800_000_000_02, MERCATOR},
		{"Sydney center longitude", 151.209_299_999_999_98, MERCATOR},
		{"Sydney camera x", 0.920_025_833_333_333_2, MERCATOR},
		{"Sydney camera y", 0.600_092_251_458_776_2, MERCATOR},
		{"Sydney camera z", 0.191_283_082_755_496_02, MERCATOR},
		{"Sydney screen x", 390.023_731_355_705_93, THROUGH_SCREEN},
		{"Sydney screen y", 289.980_820_677_516_9, THROUGH_SCREEN},
		{"Sydney at screen latitude", -47.379_211_768_724_836, THROUGH_SCREEN},
		{"Sydney at screen longitude", 178.081_512_635_435_4, THROUGH_SCREEN},
		{"Sydney max pitch scale factor", 1.0, MAX_PITCH_SCALE_FACTOR},
		{"Sydney moved latitude", -18.999_444_839_858_203, THROUGH_SCREEN},
		{"Sydney moved longitude", 132.136_443_484_529_14, THROUGH_SCREEN},
		{"Sydney from camera latitude", -33.868_800_000_000_02, MERCATOR},
		{"Sydney from camera longitude", 151.209_299_999_999_98, MERCATOR},
		{"Sydney from camera zoom", 3.2, MERCATOR},
		{"Sydney eased latitude", -31.944_653_580_490_49, MERCATOR},
		{"Sydney eased longitude", 148.321_864_404_078_1, MERCATOR},
		{"Sydney eased zoom", 4.434_648_613_495_041, MERCATOR},
		{"Sydney flown latitude", -31.996_632_184_023_433, MERCATOR},
		{"Sydney flown longitude", 148.399_052_722_951_35, MERCATOR},
		{"Sydney flown zoom", 4.431_189_851_753_509, MERCATOR},
		{"Arctic center latitude", 69.115_018_594_564_19, MERCATOR},
		{"Arctic center longitude", 170.25, MERCATOR},
		{"Arctic camera x", 0.868_773_114_374_953_6, MERCATOR},
		{"Arctic camera y", 0.821_467_012_244_570_4, MERCATOR},
		{"Arctic camera z", 0.346_259_366_253_257_8, MERCATOR},
		{"Arctic screen x", 483.831_518_150_223_64, THROUGH_SCREEN},
		{"Arctic screen y", 304.147_715_904_699_1, THROUGH_SCREEN},
		{"Arctic at screen latitude", 15.513_337_760_683_484, THROUGH_SCREEN},
		{"Arctic at screen longitude", 87.665_272_005_597_84, THROUGH_SCREEN},
		{"Arctic max pitch scale factor", 1.169_744_133_949_279_8, MAX_PITCH_SCALE_FACTOR},
		{"Arctic moved latitude", 69.115_018_594_564_19, THROUGH_SCREEN},
		{"Arctic moved longitude", 248.234_696_374_541_24, THROUGH_SCREEN},
		{"Arctic from camera latitude", 69.115_018_594_564_19, MERCATOR},
		{"Arctic from camera longitude", 170.25, MERCATOR},
		{"Arctic from camera zoom", 1.7, MERCATOR},
		{"Arctic eased latitude", 80.847_775_144_839_19, MERCATOR},
		{"Arctic eased longitude", 167.362_564_404_078_1, MERCATOR},
		{"Arctic eased zoom", 2.934_648_613_495_041, MERCATOR},
		{"Arctic flown latitude", 80.691_007_366_241_85, MERCATOR},
		{"Arctic flown longitude", 167.431_466_191_662_6, MERCATOR},
		{"Arctic flown zoom", 2.895_264_021_176_888, MERCATOR},
	}
	answers := mercator_answers()
	if !testing.expect_value(t, len(expected), len(answers)) {
		return
	}
	for e, i in expected {
		answer := answers[i]
		testing.expect_value(t, e.label, answer.label)
		off := abs(e.value - answer.answer) > e.relative * abs(e.value)
		testing.expectf(t, !off, "%s: %v is not %v", e.label, answer.answer, e.value)
	}
}
