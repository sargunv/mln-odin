#+test
#+private file
package mln_style

import "core:slice"
import "core:testing"
import "mln:support/testkit"

@(test)
interpolate__tests__f32_interpolates_in_f64 :: proc(t: ^testing.T) {
	testkit.begin(t)
	a: f32 = 0.1
	b: f32 = 0.7
	expected := f32(f64(a) * 0.7 + f64(b) * 0.3)
	testing.expect_value(t, f32_interpolate(a, b, 0.3), expected)
	testing.expect_value(t, array_interpolate([2]f32{a, b}, [2]f32{b, a}, 0.3)[0], expected)
}

// The location, which must be valid.
lat_lng :: proc(t: ^testing.T, lat, lon: f64, loc := #caller_location) -> Lat_Lng {
	value, err := lat_lng_make(lat, lon)
	testing.expect(t, err == nil, "LatLng::new failed", loc = loc)
	return value
}

@(test)
interpolate__tests__lat_lng_interpolates_each_coordinate :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 10.0, 20.0), lat_lng(t, 30.0, 60.0), 0.25),
		lat_lng(t, 15.0, 30.0),
	)
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 10.0, 20.0), lat_lng(t, 30.0, 60.0), 0.0),
		lat_lng(t, 10.0, 20.0),
	)
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 10.0, 20.0), lat_lng(t, 30.0, 60.0), 1.0),
		lat_lng(t, 30.0, 60.0),
	)
}

@(test)
interpolate__tests__lat_lng_crosses_the_antimeridian_when_shorter :: proc(t: ^testing.T) {
	testkit.begin(t)
	// East across it, and west.
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 0.0, 170.0), lat_lng(t, 0.0, -170.0), 0.25),
		lat_lng(t, 0.0, 175.0),
	)
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 0.0, 170.0), lat_lng(t, 0.0, -170.0), 0.75),
		lat_lng(t, 0.0, -175.0),
	)
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 0.0, -170.0), lat_lng(t, 0.0, 170.0), 0.75),
		lat_lng(t, 0.0, 175.0),
	)
	// Not across it when the way through 0 is shorter.
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 0.0, -80.0), lat_lng(t, 0.0, 80.0), 0.5),
		lat_lng(t, 0.0, 0.0),
	)
}

@(test)
interpolate__tests__lat_lng_wraps_the_result :: proc(t: ^testing.T) {
	testkit.begin(t)
	// An unwrapped endpoint takes the same path as its wrapped twin.
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 0.0, 530.0), lat_lng(t, 0.0, -170.0), 0.25),
		lat_lng(t, 0.0, 175.0),
	)
	testing.expect_value(
		t,
		lat_lng_interpolate(lat_lng(t, 0.0, 10.0), lat_lng(t, 0.0, 380.0), 0.5),
		lat_lng(t, 0.0, 15.0),
	)
}

@(test)
interpolate__tests__interpolation_factor_is_exponential_within_the_range :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, interpolation_factor(1.0, Range(f64){min = 0.0, max = 10.0}, 5.0), 0.5)
	testing.expect_value(t, interpolation_factor(2.0, Range(f64){min = 3.0, max = 3.0}, 5.0), 0.0)
	testing.expect_value(t, interpolation_factor(2.0, Range(f64){min = 0.0, max = 2.0}, 1.0), 1.0 / 3.0)
}

// The values that nothing blends with, a point, and the types that don't
// interpolate, whose result owns a copy of `self`.
@(test)
port__interpolate__each_type_blends_or_keeps_itself :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, NO_NUMBER, min(f32))
	testing.expect_value(t, interpolate(NO_NUMBER, f32(3), 0.25), 3)
	testing.expect_value(t, interpolate(f32(3), NO_NUMBER, 0.25), NO_NUMBER)
	testing.expect_value(t, interpolate(COLOR_NONE, COLOR_RED, 0.25), COLOR_RED)
	testing.expect_value(t, interpolate(COLOR_RED, COLOR_NONE, 0.25), COLOR_NONE)
	testing.expect_value(
		t,
		interpolate(COLOR_BLACK, COLOR_WHITE, 0.25),
		color_interpolate(COLOR_BLACK, COLOR_WHITE, 0.25, .Rgb),
	)
	testing.expect_value(t, interpolate([2]f64{0, 10}, [2]f64{4, 20}, 0.25), [2]f64{1, 12.5})
	testing.expect_value(
		t,
		interpolate(
			Padding{top = 0, right = 10, bottom = 20, left = 30},
			Padding{top = 4, right = 20, bottom = 40, left = 70},
			0.25,
		),
		Padding{top = 1, right = 12.5, bottom = 25, left = 40},
	)
	testing.expect(t, interpolate(true, false, 1.0) && !interpolate(false, true, 1.0))

	text := interpolate("a", "b", 1.0)
	defer delete(text)
	testing.expect_value(t, text, "a")
	strings_ := slice.clone_to_dynamic([]string{"a", "b"}, context.temp_allocator)
	kept := interpolate(strings_, strings_, 1.0)
	testing.expect(t, slice.equal(kept[:], []string{"a", "b"}))
	for s in kept {
		delete(s)
	}
	delete(kept)
}
