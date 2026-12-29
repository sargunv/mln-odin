#+test
#+private file
package mln_style

import "core:math"
import "core:testing"
import "mln:support/testkit"

// A valid coordinate; panics on one that isn't.
ll :: proc(lat, lon: f64) -> Lat_Lng {
	lat_lng, err := lat_lng_make(lat, lon)
	if err != nil {
		panic("LatLng::new failed")
	}
	return lat_lng
}

// The start moves by whole turns to within half a turn of the end, from
// longitudes just under a turn apart, whose difference rounds to a
// whole turn, or more than a turn apart.
@(test)
geo__tests__the_shortest_path_starts_within_half_a_turn_of_its_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		start:     f64,
		end:       f64,
		unwrapped: f64,
	}
	cases := [?]Case {
		{10.0, 20.0, 10.0},
		{170.0, -170.0, -190.0},
		{-170.0, 170.0, 190.0},
		{179.999_999_999_999_97, -180.0, -180.0},
		{-180.0, 180.0, 180.0},
		{-200.0, 200.0, 160.0},
		{900.0, 0.0, -180.0},
	}
	for c in cases {
		lat_lng := ll(0.0, c.start)
		lat_lng_unwrap_for_shortest_path(&lat_lng, ll(0.0, c.end))
		testing.expectf(t, lat_lng.lon == c.unwrapped, "%v to %v", c.start, c.end)
	}
}

@(test)
geo__tests__invalid_coordinates_fail_with_a_message :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		lat:     f64,
		lon:     f64,
		message: string,
	}
	cases := [?]Case {
		{math.nan_f64(), 0.0, "latitude must not be NaN"},
		{0.0, math.nan_f64(), "longitude must not be NaN"},
		{91.0, 0.0, "latitude must be between -90 and 90"},
		{0.0, math.inf_f64(1), "longitude must not be infinite"},
	}
	for c in cases {
		_, err := lat_lng_make(c.lat, c.lon)
		testing.expectf(
			t,
			err != nil && err.kind == .Invalid_Argument && err.message == c.message,
			"%v, %v",
			c.lat,
			c.lon,
		)
	}
	testing.expect_value(t, ll(45.0, 190.0).lon, 190.0)
}

@(test)
geo__tests__saturating_clamps_and_zeroes_what_new_rejects :: proc(t: ^testing.T) {
	testkit.begin(t)
	lat_lng := lat_lng_saturating(math.nan_f64(), math.inf_f64(1), .Unwrapped)
	testing.expect_value(t, [2]f64{0.0, max(f64)}, [2]f64{lat_lng.lat, lat_lng.lon})
	lat_lng = lat_lng_saturating(-100.0, math.nan_f64(), .Unwrapped)
	testing.expect_value(t, [2]f64{-90.0, 0.0}, [2]f64{lat_lng.lat, lat_lng.lon})
	testing.expect_value(t, 190.0 - 360.0, lat_lng_saturating(0.0, 190.0, .Wrapped).lon)
}

@(test)
geo__tests__wrapping_brings_a_longitude_within_180 :: proc(t: ^testing.T) {
	testkit.begin(t)
	cases := [?][2]f64 {
		{-180.1, 179.9},
		{180.9, -179.1},
		{190.0, -170.0},
		{-360.5, -0.5},
		{360.5, 0.5},
		{360_000.5, 0.5},
	}
	for c in cases {
		lon, wrapped := c[0], c[1]
		testkit.expect_abs_diff_eq(t, lat_lng_wrapped(ll(0.0, lon)).lon, wrapped, epsilon = 1e-9)
		with_mode, err := lat_lng_with_mode(0.0, lon, .Wrapped)
		if !testing.expect(t, err == nil) {
			return
		}
		testkit.expect_abs_diff_eq(t, with_mode.lon, wrapped, epsilon = 1e-9)
	}
}

@(test)
geo__tests__a_tiles_corner_and_bounds :: proc(t: ^testing.T) {
	testkit.begin(t)
	Corner_Case :: struct {
		z:    u8,
		x:    u32,
		y:    u32,
		wrap: i16,
		lat:  f64,
		lon:  f64,
	}
	corners := [?]Corner_Case {
		{0, 0, 0, 0, LATITUDE_MAX, -LONGITUDE_MAX},
		{19, 0, 0, 0, LATITUDE_MAX, -LONGITUDE_MAX},
		{0, 0, 0, 1, LATITUDE_MAX, LONGITUDE_MAX},
		{0, 0, 0, -1, LATITUDE_MAX, -540.0},
	}
	for c in corners {
		corner := lat_lng_from_unwrapped_tile(c.z, c.x, c.y, c.wrap)
		got := [2]f64{corner.lat, corner.lon}
		want := [2]f64{c.lat, c.lon}
		testkit.expect_abs_diff_eq(t, got[:], want[:], epsilon = 1e-9)
	}
	Bounds_Case :: struct {
		z:                     u8,
		x:                     u32,
		y:                     u32,
		west_south_east_north: [4]f64,
	}
	tiles := [?]Bounds_Case {
		{0, 0, 0, {-LONGITUDE_MAX, -LATITUDE_MAX, LONGITUDE_MAX, LATITUDE_MAX}},
		{1, 0, 1, {-LONGITUDE_MAX, -LATITUDE_MAX, 0.0, 0.0}},
		{1, 1, 1, {0.0, -LATITUDE_MAX, LONGITUDE_MAX, 0.0}},
		{1, 0, 0, {-LONGITUDE_MAX, 0.0, 0.0, LATITUDE_MAX}},
	}
	for &c in tiles {
		bounds := lat_lng_bounds_from_canonical_tile(c.z, c.x, c.y)
		edges := [4]f64{bounds.sw.lon, bounds.sw.lat, bounds.ne.lon, bounds.ne.lat}
		testkit.expect_abs_diff_eq(t, edges[:], c.west_south_east_north[:], epsilon = 1e-9)
	}
}

@(test)
geo__tests__hull_spans_two_opposite_corners_in_either_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	s, w, n, e := 1.0, 2.0, 3.0, 4.0
	pairs := [?][2]Lat_Lng{{ll(s, w), ll(n, e)}, {ll(n, e), ll(s, w)}, {ll(s, e), ll(n, w)}, {ll(n, w), ll(s, e)}}
	for pair in pairs {
		a, b := pair[0], pair[1]
		bounds := lat_lng_bounds_hull(a, b)
		testing.expectf(
			t,
			[4]f64{bounds.sw.lat, bounds.sw.lon, bounds.ne.lat, bounds.ne.lon} == [4]f64{s, w, n, e},
			"%v, %v",
			a,
			b,
		)
		testing.expect_value(
			t,
			[5]Lat_Lng {
				bounds.sw,
				lat_lng_bounds_southeast(&bounds),
				bounds.ne,
				lat_lng_bounds_northwest(&bounds),
				lat_lng_bounds_center(&bounds),
			},
			[5]Lat_Lng{ll(s, w), ll(s, e), ll(n, e), ll(n, w), ll(2.0, 3.0)},
		)
	}
	singleton := lat_lng_bounds_singleton(ll(s, w))
	testing.expect_value(
		t,
		[4]f64{singleton.sw.lat, singleton.sw.lon, singleton.ne.lat, singleton.ne.lon},
		[4]f64{s, w, s, w},
	)
	world := LAT_LNG_BOUNDS_WORLD
	testing.expect_value(
		t,
		[4]f64{world.sw.lat, world.sw.lon, world.ne.lat, world.ne.lon},
		[4]f64{-90.0, -180.0, 90.0, 180.0},
	)
	empty := lat_lng_bounds_empty()
	testing.expect(t, lat_lng_bounds_is_empty(&empty))
	testing.expect(t, !lat_lng_bounds_is_empty(&world))
}

@(test)
geo__tests__extending_empty_bounds_covers_the_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := lat_lng_bounds_empty()
	testing.expect(t, !lat_lng_bounds_valid(&b))
	ne, ne_err := lat_lng_make(10.0, 20.0)
	if !testing.expect(t, ne_err == nil) {
		return
	}
	lat_lng_bounds_extend(&b, ne)
	sw, sw_err := lat_lng_make(-10.0, -20.0)
	if !testing.expect(t, sw_err == nil) {
		return
	}
	lat_lng_bounds_extend(&b, sw)
	testing.expect(t, lat_lng_bounds_valid(&b))
	inside, inside_err := lat_lng_make(0.0, 0.0)
	if !testing.expect(t, inside_err == nil) {
		return
	}
	testing.expect(t, lat_lng_bounds_contains(&b, inside))
	outside, outside_err := lat_lng_make(11.0, 0.0)
	if !testing.expect(t, outside_err == nil) {
		return
	}
	testing.expect(t, !lat_lng_bounds_contains(&b, outside))
}

// Unwrapped, bounds contain the points between their edges; wrapped,
// also the points a whole number of worlds away from them.
@(test)
geo__tests__contains_a_point_between_its_edges_or_wrapped_into_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	within_100 := lat_lng_bounds_hull(ll(50.0, -100.0), ll(-50.0, 100.0))
	within_160 := lat_lng_bounds_hull(ll(50.0, -160.0), ll(-50.0, 160.0))
	across_antimeridian := lat_lng_bounds_hull(ll(50.0, -200.0), ll(-50.0, -160.0))
	Case :: struct {
		bounds:    Lat_Lng_Bounds,
		point:     Lat_Lng,
		unwrapped: bool,
		wrapped:   bool,
	}
	cases := [?]Case {
		{within_100, ll(0.0, -100.0), true, true},
		{within_100, ll(-50.0, 100.0), true, true},
		{within_100, ll(0.0, 170.0), false, false},
		{within_100, ll(0.0, 365.0), false, true},
		{within_160, ll(0.0, 170.0), false, false},
		{within_160, ll(0.0, -170.0), false, false},
		{across_antimeridian, ll(0.0, -170.0), true, true},
		{across_antimeridian, ll(0.0, 170.0), false, true},
		{across_antimeridian, ll(0.0, 190.0), false, true},
		{across_antimeridian, ll(0.0, 541.0), false, true},
	}
	for &c in cases {
		testing.expectf(t, lat_lng_bounds_contains(&c.bounds, c.point) == c.unwrapped, "%v %v", c.bounds, c.point)
		testing.expectf(
			t,
			lat_lng_bounds_contains_with_mode(&c.bounds, c.point, .Wrapped) == c.wrapped,
			"%v %v wrapped",
			c.bounds,
			c.point,
		)
	}
}

@(test)
geo__tests__wrapped_world_contains_all_longitudes :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := LAT_LNG_BOUNDS_WORLD
	testing.expect(t, lat_lng_bounds_contains_with_mode(&world, ll(0.0, 20.0), .Wrapped))
	testing.expect(t, lat_lng_bounds_contains_with_mode(&world, ll(0.0, 380.0), .Wrapped))
	wide := lat_lng_bounds_hull(ll(-5.0, 0.0), ll(5.0, 400.0))
	testing.expect(t, lat_lng_bounds_contains_with_mode(&wide, ll(0.0, -90.0), .Wrapped))
	testing.expect(t, !lat_lng_bounds_contains_with_mode(&wide, ll(6.0, -90.0), .Wrapped))
}

// A longitude takes its copy nearest bounds narrower than a full turn,
// the one east of the center at half a turn, and the copy of that copy
// is itself. Bounds a full turn wide or wider keep the longitude.
@(test)
geo__tests__nearest_copy_is_the_one_nearest_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	narrow := lat_lng_bounds_hull(ll(-10.0, -10.0), ll(10.0, 10.0))
	world := LAT_LNG_BOUNDS_WORLD
	wide := lat_lng_bounds_hull(ll(-10.0, -900.0), ll(10.0, 900.0))
	Case :: struct {
		bounds:            Lat_Lng_Bounds,
		longitude:         f64,
		nearest_longitude: f64,
	}
	cases := [?]Case {
		{narrow, 0.0, 0.0},
		{narrow, 350.0, -10.0},
		{narrow, -190.0, 170.0},
		{narrow, 180.0, 180.0},
		{narrow, -180.0, 180.0},
		{narrow, 540.0, 180.0},
		{world, 200.0, 200.0},
		{wide, 380.0, 380.0},
	}
	for &c in cases {
		nearest := lat_lng_bounds_nearest_copy(&c.bounds, ll(5.0, c.longitude))
		expected, err := unwrapped_lat_lng_make(5.0, c.nearest_longitude)
		if !testing.expect(t, err == nil) {
			return
		}
		testing.expectf(t, expected == nearest, "%v near %v", c.longitude, c.bounds)
		testing.expectf(
			t,
			nearest == lat_lng_bounds_nearest_copy(&c.bounds, Lat_Lng(nearest)),
			"%v again near %v",
			c.longitude,
			c.bounds,
		)
	}
}

// Infinite bounds constrain nothing, yet contain only what the world
// does.
@(test)
geo__tests__infinite_bounds_contain_what_the_world_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := LAT_LNG_BOUNDS_INFINITE
	point, err := lat_lng_make(0.0, 200.0)
	if !testing.expect(t, err == nil) {
		return
	}
	testing.expect(t, !lat_lng_bounds_contains(&b, point))
	testing.expect_value(t, lat_lng_bounds_constrain(&b, ll(0.0, 200.0)), ll(0.0, 200.0))
	infinite := LAT_LNG_BOUNDS_INFINITE
	world := LAT_LNG_BOUNDS_WORLD
	testing.expect(t, !lat_lng_bounds_equal(&infinite, &world))
}

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
	}
}

// Hashes the coordinates' bits, every NaN as one.
fnv_lat_lng :: proc(hash_: ^u64, lat_lng: Lat_Lng) {
	for value in ([2]f64{lat_lng.lat, lat_lng.lon}) {
		fnv_u64(hash_, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
	}
}

// The oracle's xorshift64.
rng_next :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

// In [-1, 1).
rng_unit :: proc(state: ^u64) -> f64 {
	return f64(rng_next(state) >> 11) / 9_007_199_254_740_992.0 * 2.0 - 1.0
}

rng_point :: proc(state: ^u64, max_lon: f64) -> Lat_Lng {
	lat := rng_unit(state) * 90.0
	lon := rng_unit(state) * max_lon
	return ll(lat, lon)
}

// Bit for bit: tiles' corners, and locations and bounds of random points. The
// hashes come from the oracle.
@(test)
port__geo__random_points_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := u64(0x9e3779b97f4a7c15)
	hash_ := FNV_OFFSET
	for _ in 0 ..< 200_000 {
		z := u8(rng_next(&state) % 31)
		x := u32(rng_next(&state) % (1 << z))
		y := u32(rng_next(&state) % (1 << z))
		wrap_ := i16(rng_next(&state) % 7) - 3
		fnv_lat_lng(&hash_, lat_lng_from_unwrapped_tile(z, x, y, wrap_))
		tile := lat_lng_bounds_from_canonical_tile(z, x, y)
		fnv_lat_lng(&hash_, tile.sw)
		fnv_lat_lng(&hash_, tile.ne)
		fnv_lat_lng(&hash_, lat_lng_bounds_center(&tile))
	}
	testing.expectf(t, testkit.golden_hash(hash_, 0x9d22d7b13a5d99ce), "0x%x", hash_)

	hash_ = FNV_OFFSET
	max_lons := [4]f64{180.0, 720.0, 1e6, 1e300}
	for i in 0 ..< 200_000 {
		max_lon := max_lons[i % 4]
		a := rng_point(&state, max_lon)
		b := rng_point(&state, max_lon)
		c := rng_point(&state, max_lon)
		fnv_lat_lng(&hash_, lat_lng_wrapped(a))
		wrapped, err := lat_lng_with_mode(a.lat, a.lon, .Wrapped)
		if !testing.expect(t, err == nil) {
			return
		}
		fnv_lat_lng(&hash_, wrapped)
		path := Unwrapped_Lat_Lng(a)
		unwrapped_lat_lng_unwrap_for_shortest_path(&path, Unwrapped_Lat_Lng(b))
		fnv_lat_lng(&hash_, Lat_Lng{path.lat, path.lon})
		fnv_lat_lng(&hash_, unwrapped_lat_lng_wrapped(path))
		choices := [4]Lat_Lng_Bounds {
			lat_lng_bounds_hull(a, b),
			lat_lng_bounds_singleton(a),
			LAT_LNG_BOUNDS_INFINITE,
			lat_lng_bounds_empty(),
		}
		bounds := choices[i / 4 % 4]
		fnv_lat_lng(&hash_, bounds.sw)
		fnv_lat_lng(&hash_, lat_lng_bounds_southeast(&bounds))
		fnv_lat_lng(&hash_, bounds.ne)
		fnv_lat_lng(&hash_, lat_lng_bounds_northwest(&bounds))
		fnv_lat_lng(&hash_, lat_lng_bounds_center(&bounds))
		fnv_lat_lng(&hash_, Lat_Lng(lat_lng_bounds_nearest_copy(&bounds, c)))
		fnv_lat_lng(&hash_, lat_lng_bounds_constrain(&bounds, c))
		fnv_u64(&hash_, u64(lat_lng_bounds_valid(&bounds)))
		fnv_u64(&hash_, u64(lat_lng_bounds_is_empty(&bounds)))
		fnv_u64(&hash_, u64(lat_lng_bounds_crosses_antimeridian(&bounds)))
		fnv_u64(&hash_, u64(lat_lng_bounds_contains(&bounds, c)))
		fnv_u64(&hash_, u64(lat_lng_bounds_contains_with_mode(&bounds, c, .Wrapped)))
	}
	testing.expectf(t, testkit.golden_hash(hash_, 0xdc54e7a084916a6f), "0x%x", hash_)

	hash_ = FNV_OFFSET
	inf := math.inf_f64(1)
	neg_zero := math.copy_sign(f64(0), -1)
	odd := [?]f64{math.nan_f64(), inf, -inf, max(f64), min(f64), neg_zero, 0.0, 90.0, -90.5, 180.0, -180.0, 540.0}
	for lat in odd {
		for lon in odd {
			for mode in Wrap_Mode {
				fnv_lat_lng(&hash_, lat_lng_saturating(lat, lon, mode))
				if made, err := lat_lng_with_mode(lat, lon, mode); err == nil {
					fnv_lat_lng(&hash_, made)
				} else {
					fnv_u64(&hash_, 1)
				}
			}
		}
	}
	testing.expect_value(t, hash_, 0x3f6f08ad15729913)
}

// Both corners of bounded bounds count.
@(test)
port__geo__bounds_are_equal_corner_by_corner :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := lat_lng_bounds_hull(ll(0.0, 0.0), ll(1.0, 1.0))
	same := lat_lng_bounds_hull(ll(1.0, 1.0), ll(0.0, 0.0))
	other_sw := lat_lng_bounds_hull(ll(0.5, 0.0), ll(1.0, 1.0))
	other_ne := lat_lng_bounds_hull(ll(0.0, 0.0), ll(1.0, 2.0))
	testing.expect(t, lat_lng_bounds_equal(&a, &same))
	testing.expect(t, !lat_lng_bounds_equal(&a, &other_sw) && !lat_lng_bounds_equal(&a, &other_ne))
	// Infinite bounds are equal whatever their corners are.
	infinite := LAT_LNG_BOUNDS_INFINITE
	moved := infinite
	moved.sw = ll(1.0, 1.0)
	testing.expect(t, lat_lng_bounds_equal(&infinite, &moved))

	_, err := lat_lng_make(90.0, 0.0)
	testing.expect(t, err == nil)
	// Exactly half a turn apart is no shorter the other way, and bounds of
	// exactly a full turn keep every longitude.
	half := ll(0.0, 180.0)
	lat_lng_unwrap_for_shortest_path(&half, ll(0.0, 0.0))
	testing.expect_value(t, half, ll(0.0, 180.0))
	world := LAT_LNG_BOUNDS_WORLD
	testing.expect_value(t, Lat_Lng(lat_lng_bounds_nearest_copy(&world, ll(0.0, 541.0))), ll(0.0, 541.0))
}
