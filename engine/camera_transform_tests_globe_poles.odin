#+test
#+private file
package mln_engine

import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

// The globe's pole: how far toward it the center goes at a zoom, and the
// jumps, eases, flights and zooms that reach it.

latitude_of :: proc(transform: ^Transform) -> f64 {
	return center(transform).lat
}

longitude_of :: proc(transform: ^Transform) -> f64 {
	return center(transform).lon
}

zoom_of :: proc(transform: ^Transform) -> f64 {
	return view_zoom(&transform.state.view)
}

// A camera's latitude, longitude and zoom.
At :: struct {
	latitude:  f64,
	longitude: f64,
	zoom:      f64,
}

// The center reaches the pole while the area past the Mercator range fits
// in the view, and comes back to the edge of the range as a zoom in grows
// that area past it.
@(test)
camera__transform__tests__globe_poles__center_reaches_the_pole_at_low_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		transform := square_globe(ll(60.2, 0.0), 8.0)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{center = ll(90.0, 0.0), zoom = 0.0})
		testing.expect_value(t, latitude_of(&transform), 90.0)
		testkit.expect_abs_diff_eq(t, 0.0, zoom_of(&transform), epsilon = 1e-9)
	}
	{
		transform := square_globe(ll(0.0, 0.0), 0.0)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{center = ll(90.0, 0.0), zoom = 2.0})
		testkit.expect_abs_diff_eq(t, 88.577_509_403_650_21, latitude_of(&transform), epsilon = 1e-6)
	}

	Case :: struct {
		zoom:     f64,
		latitude: f64,
	}
	cases := [?]Case {
		{1.0, 90.0},
		{1.5, 90.0},
		{2.0, 88.577_509_403_650_21},
		{2.5, 87.061_492_910_903_57},
		{3.0, 85.989_507_368_491_77},
		{4.0, mln_style.LATITUDE_MAX},
	}
	for c in cases {
		transform := square_globe(ll(90.0, 0.0), 0.5)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{zoom = c.zoom})
		testkit.expect_abs_diff_eq(t, c.latitude, latitude_of(&transform), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, c.zoom, zoom_of(&transform), epsilon = 1e-9)
	}
}

// A zoom anchored on the middle of the view, with the center on the pole,
// zooms around the pole, a location with no longitude of its own. The center
// keeps its meridian, however far from the prime meridian, and comes down it
// once the zoom in brings the pole's area past the view. A zoom around the
// pole from below it keeps the center, and the pole moves off the anchor.
@(test)
camera__transform__tests__globe_poles__zoom_around_the_pole_keeps_the_centers_meridian :: proc(t: ^testing.T) {
	testkit.begin(t)
	latitudes := [?]f64 {
		90.0,
		90.0,
		90.0,
		90.0,
		90.0,
		90.0,
		89.773_913_827_954_5,
		89.347_172_694_364_29,
		88.949_009_137_878_8,
		88.577_509_403_650_21,
		88.230_887_895_267_78,
		87.907_478_592_370_72,
		87.605_727_042_997_84,
		87.324_182_892_185_6,
		87.061_492_910_903_57,
		86.816_394_491_821_24,
		86.587_709_580_643_92,
		86.374_339_013_848_81,
		86.175_257_235_606_07,
	}
	for longitude in ([?]f64{30.0, 120.0}) {
		transform := square_globe(ll(90.0, longitude), 1.0)
		defer transform_destroy(&transform)
		zoom := 1.0
		for latitude in latitudes {
			zoom += 0.1
			transform_jump_to(&transform, &Camera_Options{zoom = zoom, anchor = sc(256.0, 256.0)})
			testkit.expect_abs_diff_eq(t, longitude, longitude_of(&transform), epsilon = 1e-9)
			testkit.expect_abs_diff_eq(t, latitude, latitude_of(&transform), epsilon = 1e-6)
		}
	}

	transform := square_globe(ll(88.0, 30.0), 1.5)
	defer transform_destroy(&transform)
	north_pole := ll(90.0, 0.0)
	pole := transform_lat_lng_to_screen_coordinate(&transform, &north_pole)
	transform_jump_to(&transform, &Camera_Options{zoom = 1.7, anchor = pole})
	testkit.expect_abs_diff_eq(t, 88.0, latitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 30.0, longitude_of(&transform), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(
		t,
		149.153_336_599_914_16,
		transform_lat_lng_to_screen_coordinate(&transform, &north_pole).y,
		epsilon = 1e-4,
	)
}

// Moving the center alone keeps the planet's size. A jump, ease and flight
// can all reach the same latitude when the polar cap fits in the view.
@(test)
camera__transform__tests__globe_poles__center_only_moves_reach_the_same_latitude_near_the_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	landing_zoom := -0.512_965_868_530_333_8
	animation := linear_second()
	jump := square_globe(ll(10.0, 0.0), 3.0)
	defer transform_destroy(&jump)
	transform_jump_to(&jump, &Camera_Options{center = ll(89.0, 30.0)})
	testkit.expect_abs_diff_eq(t, 89.0, latitude_of(&jump), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, 30.0, longitude_of(&jump), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, landing_zoom, zoom_of(&jump), epsilon = 1e-6)

	ease := square_globe(ll(10.0, 0.0), 3.0)
	defer transform_destroy(&ease)
	start := start_clock(&ease)
	transform_ease_to(&ease, &Camera_Options{center = ll(89.0, 30.0)}, &animation)
	run_to(&ease, start, 0.5)
	testkit.expect_abs_diff_eq(t, 49.5, latitude_of(&ease), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 7.785_022_180_215_378, longitude_of(&ease), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 2.399_372_004_308_248_5, zoom_of(&ease), epsilon = 1e-6)
	run_to(&ease, start, 1.0)
	testkit.expect_abs_diff_eq(t, 89.0, latitude_of(&ease), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, 30.0, longitude_of(&ease), epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, landing_zoom, zoom_of(&ease), epsilon = 1e-6)

	fly := square_globe(ll(10.0, 0.0), 3.0)
	defer transform_destroy(&fly)
	start = start_clock(&fly)
	transform_fly_to(&fly, &Camera_Options{center = ll(89.0, 30.0)}, &animation, false)
	run_to(&fly, start, 1.0)
	testkit.expect_abs_diff_eq(t, 89.0, latitude_of(&fly), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, landing_zoom, zoom_of(&fly), epsilon = 1e-6)
}

@(test)
camera__transform__tests__globe_poles__eases_onto_and_off_the_pole__case_1_onto_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	eases_onto_and_off_the_pole(
		t,
		square_globe(ll(60.0, 20.0), 2.0),
		Camera_Options{center = ll(90.0, 20.0), zoom = 0.0},
		{78.056_126_393_663_16, 20.0, 0.994_903_828_064_923_2},
		{90.0, 20.0, 0.0},
	)
}

@(test)
camera__transform__tests__globe_poles__eases_onto_and_off_the_pole__case_2_toward_pole_without_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	eases_onto_and_off_the_pole(
		t,
		square_globe(ll(60.0, 20.0), 1.0),
		Camera_Options{center = ll(89.5, 50.0)},
		{74.75, 29.139_640_453_666_175, 0.073_305_922_392_733_92},
		{89.5, 50.0, -1.535_051_843_768_116_9},
	)
}

@(test)
camera__transform__tests__globe_poles__eases_onto_and_off_the_pole__case_3_off_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	eases_onto_and_off_the_pole(
		t,
		square_globe(ll(90.0, 0.0), 0.0),
		Camera_Options{center = ll(30.0, 40.0), zoom = 1.0},
		{68.786_796_564_403_57, 24.852_188_049_491_588, 0.904_706_743_992_299_1},
		{30.0, 40.0, 1.0},
	)
}

@(test)
camera__transform__tests__globe_poles__eases_onto_and_off_the_pole__case_4_zoom_in_at_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	eases_onto_and_off_the_pole(
		t,
		square_globe(ll(90.0, 0.0), 0.5),
		Camera_Options{zoom = 4.0},
		{86.500_619_756_682_55, 0.0, 2.25},
		{mln_style.LATITUDE_MAX, 0.0, 4.0},
	)
}

// Eases onto, off, and at the pole, halfway and at the end: a zoom in at the
// pole eases the center back to the edge of the Mercator range. Takes
// ownership of `transform`.
eases_onto_and_off_the_pole :: proc(
	t: ^testing.T,
	transform: Transform,
	camera: Camera_Options,
	halfway: At,
	end: At,
) {
	transform, camera := transform, camera
	defer transform_destroy(&transform)
	animation := linear_second()
	start := start_clock(&transform)
	transform_ease_to(&transform, &camera, &animation)
	Step :: struct {
		time_:    f64,
		expected: At,
	}
	for step in ([?]Step{{0.5, halfway}, {1.0, end}}) {
		run_to(&transform, start, step.time_)
		latitude := latitude_of(&transform)
		testing.expectf(t, abs(step.expected.latitude - latitude) < 1e-6, "at %v s: latitude %v", step.time_, latitude)
		testkit.expect_abs_diff_eq(t, step.expected.longitude, longitude_of(&transform), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, step.expected.zoom, zoom_of(&transform), epsilon = 1e-6)
	}
}

// Flights land on the pole from zoom 8, and on a latitude next to it from
// zoom 2.
@(test)
camera__transform__tests__globe_poles__flies_onto_the_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	animation := linear_second()
	{
		transform := square_globe(ll(60.2, 0.0), 8.0)
		defer transform_destroy(&transform)
		start := start_clock(&transform)
		transform_fly_to(&transform, &Camera_Options{center = ll(90.0, 0.0), zoom = 0.0}, &animation, false)
		run_to(&transform, start, 1.0)
		testing.expect_value(t, latitude_of(&transform), 90.0)
		testkit.expect_abs_diff_eq(t, 0.0, zoom_of(&transform), epsilon = 1e-9)
	}

	transform := square_globe(ll(60.0, 20.0), 2.0)
	defer transform_destroy(&transform)
	start := start_clock(&transform)
	transform_fly_to(&transform, &Camera_Options{center = ll(89.9, 20.0), zoom = 0.0}, &animation, false)
	Step :: struct {
		k:        f64,
		latitude: f64,
		zoom:     f64,
	}
	for step in ([?]Step{{0.5, 77.690_906_278_984_27, 0.685_984_191_097_479_1}, {1.0, 89.9, 0.0}}) {
		run_to(&transform, start, step.k)
		testkit.expect_abs_diff_eq(t, step.latitude, latitude_of(&transform), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, 20.0, longitude_of(&transform), epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, step.zoom, zoom_of(&transform), epsilon = 1e-6)
	}
}

// A zoom around a point near the pole on an 800 by 600 globe: the center goes
// past the Mercator range as far as the new zoom lets it.
@(test)
camera__transform__tests__globe_poles__a_zoom_around_a_point_near_the_pole_passes_the_mercator_range :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Zoom :: struct {
		center:     mln_style.Lat_Lng,
		zoom:       f64,
		zoom_delta: f64,
		anchor:     Screen_Coordinate,
		expected:   mln_style.Lat_Lng,
	}
	zooms := [?]Zoom {
		{
			center = ll(89.0, 0.0),
			zoom = 1.0,
			zoom_delta = 1.0,
			anchor = sc(450.0, 200.0),
			expected = ll(88.224_798_015_387_9, 39.898_924_941_760_924),
		},
		{
			center = ll(90.0, 0.0),
			zoom = 0.5,
			zoom_delta = 2.0,
			anchor = sc(400.0, 300.0),
			expected = ll(87.690_553_275_798_45, 0.0),
		},
	}
	for zoom in zooms {
		transform := globe(zoom.center, zoom.zoom, 0.0, 0.0)
		defer transform_destroy(&transform)
		transform_jump_to(&transform, &Camera_Options{zoom = zoom.zoom + zoom.zoom_delta, anchor = zoom.anchor})
		testkit.expect_abs_diff_eq(t, zoom.expected.lat, latitude_of(&transform), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, zoom.expected.lon, longitude_of(&transform), epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, zoom.zoom + zoom.zoom_delta, zoom_of(&transform), epsilon = 1e-9)
	}
}
