#+test
#+private file
package mln_engine

// The world square's mappings: Mercator's, and a registered projection's
// through its converter, where the converter has no answer too.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:sync"
import "core:testing"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

ll :: proc(lat, lng: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.lat_lng_make(lat, lng)
	fmt.assertf(err == nil, "%v, %v is no location", lat, lng)
	return location
}

lat_lng :: proc(world: ^mln_style.World_Mapping, x, y: f64) -> mln_style.Lat_Lng {
	location, err := mln_style.world_mapping_lat_lng_from_world(world, &{x, y})
	fmt.assertf(err == nil, "no location at %v, %v", x, y)
	return location
}

// Free it with `mln_style.world_mapping_destroy`.
equirectangular :: proc() -> mln_style.World_Mapping {
	return mapping(tests_crs_equirectangular("test:equirectangular"))
}

// Locations near the poles, at the origin and in cities on several
// continents, `{lng, lat}`.
SAMPLES :: [6][2]f64{{0.0, 0.0}, {-89.0, -89.0}, {89.0, 89.0}, {12.5, 41.9}, {-73.98, 40.75}, {174.77, -41.29}}

// A projection that changes nothing.
same :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
	return position
}

// The identity, with an inverse that answers only inside its tile matrix
// set, -90 to 90 on both axes. Free it with `mln_style.world_mapping_destroy`.
identity_answering_inside :: proc() -> mln_style.World_Mapping {
	inverse :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
		if abs(position.x) <= 90.0 && abs(position.y) <= 90.0 {
			return position
		}
		return math.nan_f64()
	}
	return mapping(crs("test:identity-answering-inside", {call = same}, {call = inverse}, {-90.0, 90.0}, 180.0))
}

// A lng/lat rotated by 30 degrees.
rotate :: proc(position: [2]f64) -> [2]f64 {
	lng, lat := position.x, position.y
	sin, cos := support.sin_cos(f64(math.PI) / f64(6.0))
	return {lng * cos - lat * sin, lng * sin + lat * cos}
}

// What the inverse of `rotated` captures.
Rotation :: struct {
	sin, cos: f64,
}

// A CRS rotated by 30 degrees, its tile matrix set 300 units wide. Free it
// with `mln_style.world_mapping_destroy`.
rotated :: proc() -> mln_style.World_Mapping {
	sin, cos := support.sin_cos(f64(math.PI) / f64(6.0))
	forward := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {return rotate(position)},
	}
	inverse := support.closure_create(Rotation{sin, cos}, proc(env: rawptr, position: [2]f64) -> [2]f64 {
		r := (^Rotation)(env)^
		x, y := position.x, position.y
		return {x * r.cos + y * r.sin, -x * r.sin + y * r.cos}
	})
	return mapping(crs("test:rotated", forward, inverse, {-150.0, 150.0}, 300.0))
}

// Spherical Mercator written as a CRS, so its world coordinates can be
// checked against Mercator's own. Free it with
// `mln_style.world_mapping_destroy`.
mercator_as_crs :: proc() -> mln_style.World_Mapping {
	half_circumference := f64(math.PI) * mln_style.EARTH_RADIUS_M
	forward := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
			lng, lat := position.x, position.y
			phi := math.to_radians(lat)
			return {
				math.to_radians(lng) * mln_style.EARTH_RADIUS_M,
				mln_style.EARTH_RADIUS_M * support.ln(support.tan(f64(math.PI) / f64(4.0) + phi / 2.0)),
			}
		},
	}
	inverse := support.Closure(proc(env: rawptr, position: [2]f64) -> [2]f64) {
		call = proc(env: rawptr, position: [2]f64) -> [2]f64 {
			x, y := position.x, position.y
			return {
				math.to_degrees(x / mln_style.EARTH_RADIUS_M),
				math.to_degrees(2.0 * support.atan(math.exp(y / mln_style.EARTH_RADIUS_M)) - f64(math.PI) / f64(2.0)),
			}
		},
	}
	return mapping(
		crs(
			"test:mercator-as-crs",
			forward,
			inverse,
			{-half_circumference, half_circumference},
			2.0 * half_circumference,
		),
	)
}

// The identity takes lng/lat as its coordinates: tile 0's square spans 90
// degrees each way from the origin, locations round trip, and a world unit
// is its zoom 0 extent in meters wherever it is.
@(test)
geo__world_test__the_identity_takes_lng_lat_as_its_coordinates :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := identity()
	defer mln_style.world_mapping_destroy(&world)
	testing.expect_value(t, mln_style.world_mapping_name(&world), "identity")
	testing.expect(t, !mln_style.world_mapping_wraps(&world))
	Case :: struct {
		lat, lng: f64,
		place:    [2]f64,
	}
	cases := []Case {
		{45.0, 45.0, {0.75, 0.25}},
		{90.0, -90.0, {0.0, 0.0}},
		{-90.0, 90.0, {1.0, 1.0}},
		{0.0, 0.0, {0.5, 0.5}},
	}
	for c in cases {
		location := ll(c.lat, c.lng)
		testing.expect_value(t, mln_style.world_mapping_world_from_lat_lng(&world, &location), c.place)
	}
	testing.expect_value(t, lat_lng(&world, 0.75, 0.25), ll(45.0, 45.0))
	for sample in SAMPLES {
		lng, lat := sample[0], sample[1]
		location := ll(lat, lng)
		place := mln_style.world_mapping_world_from_lat_lng(&world, &location)
		back, err := mln_style.world_mapping_lat_lng_from_world(&world, &place)
		if !testing.expect(t, err == nil) do return
		testkit.expect_abs_diff_eq(t, lng, back.lon, epsilon = 5e-13)
		testkit.expect_abs_diff_eq(t, lat, back.lat, epsilon = 5e-13)
	}
	for place in ([][2]f64{{0.5, 0.5}, {0.95, 0.05}}) {
		location := lat_lng(&world, place.x, place.y)
		testing.expect_value(t, mln_style.world_mapping_height_meters_per_world_unit(&world, &location), 180.0)
	}
	testing.expect_value(t, mln_style.world_mapping_latitude_range(&world), [2]f64{-90.0, 90.0})
}

// On Mercator, a world unit spans the length of the parallel at the latitude
// on the ground, within its limit, along any step: what `Projection` makes a
// pixel at zoom 0, times the world's 512 pixels.
@(test)
geo__world_test__mercator_measures_the_ground_in_closed_form :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator := mln_style.World_Mapping{}
	for latitude in ([]f64{0.0, 45.0, -60.0, mln_style.LATITUDE_MAX, 89.0}) {
		location := ll(latitude, 0.0)
		expected := mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &location)
		for step in ([][2]f64{{1e-3, 0.0}, {0.0, 1e-3}, {0.5, 0.5}}) {
			measured := mln_style.world_mapping_ground_meters_per_world_unit(
				&mercator,
				mln_style.Crs_Lat_Lng{latitude, 10.0},
				step,
			)
			testkit.expect_relative_eq(t, expected, measured, max_relative = 1e-15)
		}
	}
}

// In a registered projection, a world unit spans the ground distance across
// a step over the step's length, which can change with the direction: an
// equirectangular world unit is 180 degrees of latitude along y, and of
// longitude along x, whose length shrinks with the latitude.
@(test)
geo__world_test__an_equirectangular_projection_measures_the_ground_across_a_step :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := equirectangular()
	defer mln_style.world_mapping_destroy(&world)
	half_meridian := f64(math.PI) * f64(6_371_008.8)
	STEP :: f64(1e-4)
	along_x :: proc(world: ^mln_style.World_Mapping, latitude: f64) -> f64 {
		return mln_style.world_mapping_ground_meters_per_world_unit(
			world,
			mln_style.Crs_Lat_Lng{latitude, 0.0},
			{STEP, 0.0},
		)
	}
	testkit.expect_relative_eq(t, half_meridian, along_x(&world, 0.0), max_relative = 1e-6)
	testkit.expect_relative_eq(t, half_meridian / 2.0, along_x(&world, 60.0), max_relative = 1e-6)
	testkit.expect_relative_eq(
		t,
		half_meridian,
		mln_style.world_mapping_ground_meters_per_world_unit(&world, mln_style.Crs_Lat_Lng{60.0, 0.0}, {0.0, STEP}),
		max_relative = 1e-6,
	)
}

@(test)
geo__world_test__a_lat_lng_past_the_edge_of_the_square_is_unclamped :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := identity()
	defer mln_style.world_mapping_destroy(&world)
	// The identity has an answer everywhere: a position east of the square
	// keeps its own longitude.
	testing.expect_value(t, lat_lng(&world, 1.25, 0.5), ll(0.0, 135.0))
	testing.expect(t, mln_style.world_mapping_has_lat_lng(&world, &{1.25, 0.5}))
	testing.expect_value(t, lat_lng(&world, 0.5, -0.5), ll(90.0, 0.0))
}

@(test)
geo__world_test__a_latitude_past_the_poles_is_clamped :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := identity()
	defer mln_style.world_mapping_destroy(&world)
	testing.expect_value(t, lat_lng(&world, 0.5, -0.1).lat, 90.0)
	testing.expect_value(t, lat_lng(&world, 0.5, 1.1).lat, -90.0)
	testing.expect(t, !mln_style.world_mapping_has_lat_lng(&world, &{0.5, -0.1}))
}

@(test)
geo__world_test__a_position_without_an_answer_uses_the_edge_toward_the_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := mapping(disc("test:disc"))
	defer mln_style.world_mapping_destroy(&world)
	testing.expect(t, !mln_style.world_mapping_has_lat_lng(&world, &{1.0, 1.0}))
	testing.expect(t, mln_style.world_mapping_has_lat_lng(&world, &{0.5, 0.5}))
	// The corner of the square has no answer, nor any position past it; the
	// last one with an answer on the line to the center is on the disc.
	edge := lat_lng(&world, 2.0, 2.0)
	longitude, latitude := edge.lon, edge.lat
	testkit.expect_abs_diff_eq(t, 90.0, support.hypot(longitude, latitude), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, -latitude, longitude, epsilon = 1e-9)
	// A position past the square whose clamped one has an answer uses that
	// one.
	testing.expect_value(t, lat_lng(&world, 1.5, 0.5), ll(0.0, 90.0))
}

// A count that a test and its converter share.
Shared_Atomic_Usize :: struct {
	using arc:    support.Arc,
	atomic_usize: int, // atomic
}

// A converter that counts its calls of `forward`.
Counting_Forward :: struct {
	crs_converter: mln_style.Crs_Converter,
	converter:     ^mln_style.Crs_Converter, // Owned.
	forward_calls: ^Shared_Atomic_Usize, // Strong.
	allocator:     runtime.Allocator, // the box's allocator
}

@(rodata)
counting_forward_vtable := mln_style.Crs_Converter_VTable {
	forward = counting_forward_forward,
	inverse = counting_forward_inverse,
	destroy = counting_forward_destroy,
}

counting_forward_forward :: proc(
	converter: ^mln_style.Crs_Converter,
	coords: []mln_style.Crs_Lat_Lng,
	positions: []mln_style.Crs_Point,
) {
	self := container_of(converter, Counting_Forward, "crs_converter")
	sync.atomic_add_explicit(&self.forward_calls.atomic_usize, 1, .Seq_Cst)
	mln_style.crs_converter_forward(self.converter, coords, positions)
}

counting_forward_inverse :: proc(
	converter: ^mln_style.Crs_Converter,
	positions: []mln_style.Crs_Point,
	coords: []mln_style.Crs_Lat_Lng,
) {
	self := container_of(converter, Counting_Forward, "crs_converter")
	mln_style.crs_converter_inverse(self.converter, positions, coords)
}

counting_forward_destroy :: proc(converter: ^mln_style.Crs_Converter) {
	self := container_of(converter, Counting_Forward, "crs_converter")
	self.converter.vtable.destroy(self.converter)
	support.arc_release(self.forward_calls)
	free(self, self.allocator)
}

@(test)
geo__world_test__a_hole_in_a_batch_stays_while_its_neighbors_convert :: proc(t: ^testing.T) {
	testkit.begin(t)
	batch := disc("test:batch")
	forward_calls := support.arc_create(Shared_Atomic_Usize{})
	defer support.arc_release(forward_calls)
	counting := new_clone(
		Counting_Forward {
			crs_converter = {vtable = &counting_forward_vtable},
			converter = batch.converter,
			forward_calls = support.arc_clone(forward_calls),
			allocator = context.allocator,
		},
	)
	batch.converter = &counting.crs_converter
	world := mapping(batch)
	defer mln_style.world_mapping_destroy(&world)

	places: [3][2]f64
	mln_style.world_mapping_world_from_lat_lngs(
		&world,
		{mln_style.Crs_Lat_Lng{45.0, -45.0}, mln_style.CRS_LAT_LNG_INVALID, mln_style.Crs_Lat_Lng{-45.0, 45.0}},
		places[:],
	)
	testing.expect_value(t, sync.atomic_load_explicit(&forward_calls.atomic_usize, .Seq_Cst), 1)
	testing.expect_value(t, places[0], [2]f64{0.25, 0.25})
	testing.expect(t, math.is_nan(places[1][0]) && math.is_nan(places[1][1]))
	testing.expect_value(t, places[2], [2]f64{0.75, 0.75})

	// The corner between them has no answer of its own and falls back to the
	// edge of the disc, while they keep theirs.
	answers: [3]mln_style.Crs_Lat_Lng = mln_style.CRS_LAT_LNG_INVALID
	mln_style.world_mapping_lat_lngs_from_world(&world, {{0.25, 0.25}, {1.0, 1.0}, {0.75, 0.75}}, answers[:])
	testing.expect_value(t, answers[0], mln_style.Crs_Lat_Lng{45.0, -45.0})
	testkit.expect_abs_diff_eq(t, 90.0, support.hypot(answers[1].longitude, answers[1].latitude), epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, -answers[1].latitude, answers[1].longitude, epsilon = 1e-9)
	testing.expect_value(t, answers[2], mln_style.Crs_Lat_Lng{-45.0, 45.0})
}

@(test)
geo__world_test__a_position_past_the_east_edge_takes_the_nearest_answer_inside :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := identity_answering_inside()
	defer mln_style.world_mapping_destroy(&world)
	testing.expect_value(t, lat_lng(&world, 1.5, 0.25), ll(45.0, 90.0))
}

@(test)
geo__world_test__a_position_past_the_edge_of_the_world_takes_the_edge_where_the_inverse_wraps :: proc(t: ^testing.T) {
	testkit.begin(t)
	inverse :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
		return {math.mod(position.x + 540.0, 360.0) - 180.0, position.y}
	}
	world := mapping(crs("test:wrapping-world", {call = same}, {call = inverse}, {-360.0, 360.0}, 720.0))
	defer mln_style.world_mapping_destroy(&world)
	past_the_east_edge := lat_lng(&world, 0.875, 0.5)
	testkit.expect_abs_diff_eq(t, 180.0, past_the_east_edge.lon, epsilon = 5e-6)
	testkit.expect_abs_diff_eq(t, 0.0, past_the_east_edge.lat, epsilon = 5e-6)
}

@(test)
geo__world_test__a_nearly_invertible_converter_keeps_its_inverse :: proc(t: ^testing.T) {
	testkit.begin(t)
	inverse :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
		return {position.x * 1.0001, position.y}
	}
	world := mapping(crs("test:approximate", {call = same}, {call = inverse}, {-90.0, 90.0}, 180.0))
	defer mln_style.world_mapping_destroy(&world)
	testkit.expect_abs_diff_eq(t, 45.0045, lat_lng(&world, 0.75, 0.5).lon, epsilon = 5e-7)
}

@(test)
geo__world_test__a_converter_that_never_leads_back_keeps_its_own_answer :: proc(t: ^testing.T) {
	testkit.begin(t)
	inverse :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
		return {position.x + 1.0, position.y}
	}
	world := mapping(crs("test:imprecise", {call = same}, {call = inverse}, {-90.0, 90.0}, 180.0))
	defer mln_style.world_mapping_destroy(&world)
	testing.expect_value(t, lat_lng(&world, 0.5, 0.5), ll(0.0, 1.0))
}

@(test)
geo__world_test__a_position_has_no_location_where_the_inverse_never_answers :: proc(t: ^testing.T) {
	testkit.begin(t)
	inverse :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
		return math.nan_f64()
	}
	world := mapping(crs("test:never", {call = same}, {call = inverse}, {-90.0, 90.0}, 180.0))
	defer mln_style.world_mapping_destroy(&world)
	_, err := mln_style.world_mapping_lat_lng_from_world(&world, &{0.5, 0.5})
	testing.expect(t, err != nil)
	coords := [1]mln_style.Crs_Lat_Lng{mln_style.CRS_LAT_LNG_INVALID}
	mln_style.world_mapping_lat_lngs_from_world(&world, {{0.5, 0.5}}, coords[:])
	testing.expect(t, !mln_style.crs_lat_lng_is_finite(coords[0]))
}

// A rotated CRS round trips lng/lat, measures world coordinates from the
// tile matrix set's origin with y growing down, and takes its zoom 0 extent
// as meters per world unit.
@(test)
geo__world_test__a_rotated_crs_measures_from_its_origin_with_y_down :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := rotated()
	defer mln_style.world_mapping_destroy(&world)
	for sample in SAMPLES {
		lng, lat := sample[0], sample[1]
		sampled := ll(lat, lng)
		place := mln_style.world_mapping_world_from_lat_lng(&world, &sampled)
		back, err := mln_style.world_mapping_lat_lng_from_world(&world, &place)
		if !testing.expect(t, err == nil) do return
		testkit.expect_abs_diff_eq(t, lng, back.lon, epsilon = 5e-11)
		testkit.expect_abs_diff_eq(t, lat, back.lat, epsilon = 5e-11)
	}
	location := lat_lng(&world, 0.25, 0.75)
	position := rotate({location.lon, location.lat})
	testkit.expect_abs_diff_eq(t, -150.0 + 0.25 * 300.0, position[0], epsilon = 5e-11)
	testkit.expect_abs_diff_eq(t, 150.0 - 0.75 * 300.0, position[1], epsilon = 5e-11)
	center_location := lat_lng(&world, 0.5, 0.5)
	testing.expect_value(t, mln_style.world_mapping_height_meters_per_world_unit(&world, &center_location), 300.0)
}

// Mercator written as a CRS projects and unprojects as Mercator does,
// and has its meters per world unit at the equator.
@(test)
geo__world_test__mercator_written_as_a_crs_maps_as_mercator :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := mercator_as_crs()
	defer mln_style.world_mapping_destroy(&world)
	mercator := mln_style.World_Mapping{}
	// Past its latitude limit, Mercator clamps the latitude.
	locations := make([dynamic][2]f64, context.temp_allocator)
	for sample in SAMPLES {
		if abs(sample[1]) <= mln_style.LATITUDE_MAX {
			append(&locations, sample)
		}
	}
	append(&locations, [2]f64{-180.0, -85.0}, [2]f64{180.0, 85.0})
	for sample in locations {
		lng, lat := sample[0], sample[1]
		location := ll(lat, lng)
		expected := mln_style.world_mapping_world_from_lat_lng(&mercator, &location)
		actual := mln_style.world_mapping_world_from_lat_lng(&world, &location)
		testkit.expect_abs_diff_eq(t, expected.x, actual.x, epsilon = 1e-12)
		testkit.expect_abs_diff_eq(t, expected.y, actual.y, epsilon = 1e-12)
	}
	for place in ([][2]f64{{0.5, 0.5}, {0.1, 0.9}, {0.999, 0.001}, {0.25, 0.75}}) {
		expected := lat_lng(&mercator, place.x, place.y)
		actual := lat_lng(&world, place.x, place.y)
		testkit.expect_abs_diff_eq(t, expected.lon, actual.lon, epsilon = 5e-11)
		testkit.expect_abs_diff_eq(t, expected.lat, actual.lat, epsilon = 5e-11)
	}
	equator := ll(0.0, 0.0)
	testkit.expect_abs_diff_eq(
		t,
		mln_style.world_mapping_height_meters_per_world_unit(&mercator, &equator),
		mln_style.world_mapping_height_meters_per_world_unit(&world, &equator),
		epsilon = 5e-7,
	)
}

@(test)
geo__world_test__declared_latitude_range_units_wraps_and_distance_metric :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Polar projection reports its declared latitude range directly.
	polar := mapping(polar_stereographic("test:polar"))
	defer mln_style.world_mapping_destroy(&polar)
	testing.expect_value(t, mln_style.world_mapping_latitude_range(&polar), [2]f64{-53.0, 90.0})

	// Planar metric with feet (0.3048 m/unit) scales height and ground identically.
	floor_crs := crs("test:floor-feet", {call = same}, {call = same}, {0.0, 200.0}, 200.0)
	floor_crs.meters_per_unit = 0.3048
	floor_crs.distance_metric = mln_style.Distance_Metric_Planar{}
	floor_crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{0.0, 120.0}, mln_style.Crs_Point{200.0, 200.0}}
	floor := mapping(floor_crs)
	defer mln_style.world_mapping_destroy(&floor)
	origin := ll(0.0, 0.0)
	testkit.expect_relative_eq(
		t,
		f64(200.0) * f64(0.3048),
		mln_style.world_mapping_height_meters_per_world_unit(&floor, &origin),
	)
	testkit.expect_relative_eq(
		t,
		f64(200.0) * f64(0.3048),
		mln_style.world_mapping_ground_meters_per_world_unit(&floor, mln_style.Crs_Lat_Lng{10.0, 10.0}, {1e-4, 0.0}),
		max_relative = 1e-12,
	)
	floor_box := mln_style.world_mapping_valid_world_box(&floor)
	testing.expect_value(t, floor_box.min, {0.0, 0.0})
	testing.expect_value(t, floor_box.max, {1.0, 0.4})

	// Wrapping cylindrical projection (EPSG:4326-like) wraps longitudes across world copies.
	eq_crs := crs("test:equirect", {call = same}, {call = same}, {-180.0, 90.0}, 360.0)
	eq_crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-180.0, -90.0}, mln_style.Crs_Point{180.0, 90.0}}
	eq_crs.wraps = true
	eq := mapping(eq_crs)
	defer mln_style.world_mapping_destroy(&eq)
	testing.expect(t, mln_style.world_mapping_wraps(&eq))
	testing.expect(t, !mln_style.world_mapping_equal(eq, mln_style.mercator))
	eq_box := mln_style.world_mapping_valid_world_box(&eq)
	testing.expect_value(t, eq_box.min, {0.0, 0.0})
	testing.expect_value(t, eq_box.max, {1.0, 0.5})
	testing.expect_value(t, mln_style.world_mapping_elastic_world_box(&eq), eq_box)
	testing.expect(t, mln_style.world_mapping_elastic_world_box(&mln_style.mercator).min.y < 0.0)
	testing.expect(t, mln_style.world_mapping_elastic_world_box(&mln_style.mercator).max.y > 1.0)
	// 270° E is -90° + 1 world copy -> world.x = 0.25 + 1.0 = 1.25.
	east := ll(0.0, 270.0)
	testkit.expect_abs_diff_eq(t, 1.25, mln_style.world_mapping_world_from_lat_lng(&eq, &east).x, epsilon = 1e-12)
	back, err := mln_style.world_mapping_lat_lng_from_world(&eq, &{1.25, 0.25})
	if !testing.expect(t, err == nil) do return
	testkit.expect_abs_diff_eq(t, 270.0, back.lon, epsilon = 1e-12)
	testkit.expect_abs_diff_eq(t, 0.0, back.lat, epsilon = 1e-12)
}

@(test)
geo__world_test__a_mercator_box_is_the_rectangle_of_its_corners :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := mln_style.World_Mapping{}
	bounds := mln_style.lat_lng_bounds_hull(ll(-10.0, -20.0), ll(30.0, 40.0))
	southwest_corner := bounds.sw
	southwest := mln_style.world_mapping_world_from_lat_lng(&world, &southwest_corner)
	northeast_corner := bounds.ne
	northeast := mln_style.world_mapping_world_from_lat_lng(&world, &northeast_corner)
	world_box := mln_style.world_mapping_lng_lat_box_to_world_box(&world, &bounds)
	testing.expect_value(t, world_box.min, {southwest.x, northeast.y})
	testing.expect_value(t, world_box.max, {northeast.x, southwest.y})
}

@(test)
geo__world_test__a_polar_cap_box_holds_its_parallel_around_the_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The corners of the cap north of 60 N are the pole, at the center of the
	// square, and one point on its edge, a circle around the pole.
	world := mapping(north_polar_stereographic("test:polar"))
	defer mln_style.world_mapping_destroy(&world)
	parallel := ll(60.0, 0.0)
	radius := mln_style.world_mapping_world_from_lat_lng(&world, &parallel).y - 0.5
	cap_ := mln_style.lat_lng_bounds_hull(ll(60.0, -180.0), ll(90.0, 180.0))
	world_box := mln_style.world_mapping_lng_lat_box_to_world_box(&world, &cap_)
	for edge in ([][2]f64{{0.5 - radius, world_box.min.x}, {0.5 - radius, world_box.min.y}}) {
		inner, outer := edge[0], edge[1]
		testing.expectf(t, outer <= inner && outer >= inner - 0.05 * radius, "%v around %v", outer, inner)
	}
	for edge in ([][2]f64{{0.5 + radius, world_box.max.x}, {0.5 + radius, world_box.max.y}}) {
		inner, outer := edge[0], edge[1]
		testing.expectf(t, outer >= inner && outer <= inner + 0.05 * radius, "%v around %v", outer, inner)
	}
}

@(test)
geo__world_test__mercator_wraps_and_spans_the_earth_up_to_its_latitude_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := mln_style.World_Mapping{}
	testing.expect(t, mln_style.world_mapping_wraps(&world))
	testing.expect_value(t, mln_style.world_mapping_name(&world), "mercator")
	testing.expect_value(
		t,
		mln_style.world_mapping_latitude_range(&world),
		[2]f64{-mln_style.LATITUDE_MAX, mln_style.LATITUDE_MAX},
	)
	extent := mln_style.world_mapping_tile_matrix_set(&world).extent_at_zoom0
	testkit.expect_abs_diff_eq(t, f64(2.0) * f64(math.PI) * mln_style.EARTH_RADIUS_M, extent, epsilon = 1e-6)
}

// Web Mercator's conversions in closed forms other than the mapping's, to check
// the mapping against.

// The offset of the map that puts `center` in the middle of a view at
// `scale`.
center_offset :: proc(center: ^mln_style.Lat_Lng, scale: f64) -> (x, y: f64) {
	world_size := scale * mln_style.TILE_SIZE_D
	latitude := mln_style.deg2rad(center^.lat)
	return -center^.lon * (world_size / 360.0), world_size / M2PI * support.asinh(support.tan(latitude))
}

// The center that the offset `x`, `y` puts in the middle of a view at
// `scale`.
center :: proc(x, y, scale: f64) -> mln_style.Lat_Lng {
	world_size := scale * mln_style.TILE_SIZE_D
	return mln_style.lat_lng_saturating(
		mln_style.rad2deg(2.0 * support.atan(math.exp(y / (world_size / M2PI))) - f64(0.5) * f64(math.PI)),
		-x / (world_size / 360.0),
		.Unwrapped,
	)
}

// The point of `lat_lng` in a world `scale` times the tile size wide, its
// latitude within the limit.
project :: proc(lat_lng: ^mln_style.Lat_Lng, scale: f64) -> (x, y: f64) {
	latitude := mln_style.clamp_f64(lat_lng^.lat, -mln_style.LATITUDE_MAX, mln_style.LATITUDE_MAX)
	k := scale * mln_style.TILE_SIZE_D / mln_style.DEGREES_MAX
	north := support.ln(support.tan(f64(math.PI) / f64(4.0) + latitude * math.PI / mln_style.DEGREES_MAX))
	x = (mln_style.LONGITUDE_MAX + lat_lng^.lon) * k
	y = (mln_style.LONGITUDE_MAX - mln_style.rad2deg(north)) * k
	return x, y
}

// The latitude and longitude of the point `x`, `y` in a world `scale` times
// the tile size wide.
unproject :: proc(x, y, scale: f64) -> (latitude, longitude: f64) {
	world_size := scale * mln_style.TILE_SIZE_D
	x_degrees, y_degrees := x * mln_style.DEGREES_MAX / world_size, y * mln_style.DEGREES_MAX / world_size
	latitude =
		support.atan(math.exp(mln_style.deg2rad(mln_style.LONGITUDE_MAX - y_degrees))) *
			mln_style.DEGREES_MAX /
			math.PI -
		90.0
	longitude = x_degrees - mln_style.LONGITUDE_MAX
	return latitude, longitude
}

// Latitudes from pole to pole a twentieth of a degree apart, with Mercator's
// latitude limit, latitudes just past it and near the poles, and the centers
// of the camera's tests. Returns temp memory.
sweep_latitudes :: proc() -> []f64 {
	latitudes := make([dynamic]f64, context.temp_allocator)
	for step in -1800 ..= 1800 {
		append(&latitudes, f64(step) / 20.0)
	}
	append(
		&latitudes,
		mln_style.LATITUDE_MAX,
		-mln_style.LATITUDE_MAX,
		85.06,
		-85.06,
		89.999_999,
		-89.999_999,
		37.7749,
		-33.8688,
		79.5,
		1e-9,
	)
	return latitudes[:]
}

// Longitudes in and past the world copy from -180 to 180.
SWEEP_LONGITUDES :: [6]f64{-200.0, -122.4194, 0.0, 12.5, 151.2093, 180.0}

// Scales from below zoom 0, where only the globe goes, past the highest
// zoom, and the scale of the world square, a tile wide. Returns temp memory.
sweep_scales :: proc() -> []f64 {
	scales := make([dynamic]f64, context.temp_allocator)
	for zoom in ([]f64{-1.5, 0.0, 1.7, 3.5, 10.0, 12.5, 22.0, 25.5}) {
		append(&scales, support.exp2(zoom))
	}
	append(&scales, f64(1.0) / mln_style.TILE_SIZE_D)
	return scales[:]
}

// Fails unless `actual` is within a few parts in 10^12 of `expected`, or of
// `magnitude`, the size of the space they're in, if that is larger.
assert_close :: proc(
	t: ^testing.T,
	expected, actual, magnitude: f64,
	what: string,
	at: [3]f64,
	loc := #caller_location,
) {
	largest := support.max_num(support.max_num(support.max_num(abs(expected), abs(actual)), magnitude), 1.0)
	tolerance := 1e-12 * largest
	testing.expectf(
		t,
		expected == actual || abs(expected - actual) <= tolerance,
		"%s at %v: %v and %v",
		what,
		at,
		expected,
		actual,
		loc = loc,
	)
}

// Mercator puts the camera's center and finds it back as the camera's closed
// forms do, past the latitude limit too, as the globe's center and an
// unconstrained one go.
@(test)
geo__world_test__mercator_converts_the_center_as_the_closed_forms_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator := mln_style.World_Mapping{}
	latitudes := sweep_latitudes()
	for scale in sweep_scales() {
		for longitude in SWEEP_LONGITUDES {
			for latitude in latitudes {
				at := [3]f64{latitude, longitude, scale}
				location := ll(latitude, longitude)
				x, y := center_offset(&location, scale)
				point := mln_style.world_mapping_project_from_center(&mercator, &location, scale)
				assert_close(t, x, -point.x, scale * mln_style.TILE_SIZE_D, "x", at)
				assert_close(t, y, -point.y, scale * mln_style.TILE_SIZE_D, "y", at)
				expected := center(x, y, scale)
				actual := mln_style.world_mapping_unproject_from_center(&mercator, &point, scale, .Unwrapped)
				testkit.expect_abs_diff_eq(t, expected.lat, actual.lat, epsilon = 1e-9)
				testkit.expect_abs_diff_eq(t, expected.lon, actual.lon, epsilon = 1e-9)
				testkit.expect_abs_diff_eq(t, latitude, actual.lat, epsilon = 1e-9)
			}
		}
	}
}

// Mercator projects and unprojects points as the closed forms do, and scales
// heights as `Projection` does.
@(test)
geo__world_test__mercator_converts_points_as_the_closed_forms_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator := mln_style.World_Mapping{}
	latitudes := sweep_latitudes()
	for longitude in SWEEP_LONGITUDES {
		for latitude in latitudes {
			location := ll(latitude, longitude)
			on_the_meridian := ll(latitude, 0.0)
			expected := mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &on_the_meridian)
			assert_close(
				t,
				expected,
				mln_style.world_mapping_height_meters_per_world_unit(&mercator, &location),
				0.0,
				"height",
				{latitude, longitude, 0.0},
			)
		}
	}
	for scale in sweep_scales() {
		for longitude in SWEEP_LONGITUDES {
			for latitude in latitudes {
				at := [3]f64{latitude, longitude, scale}
				location := ll(latitude, longitude)
				x, y := project(&location, scale)
				point := mln_style.world_mapping_project(&mercator, &location, scale)
				assert_close(t, x, point.x, scale * mln_style.TILE_SIZE_D, "x", at)
				assert_close(t, y, point.y, scale * mln_style.TILE_SIZE_D, "y", at)
			}
		}
		// Points across the world square and past it on every side.
		world_size := scale * mln_style.TILE_SIZE_D
		for column in -20 ..= 40 {
			for row in -20 ..= 40 {
				place := [2]f64{f64(column) / 20.0 + 0.012_3, f64(row) / 20.0 + 0.004_56}
				latitude, longitude := unproject(place[0] * world_size, place[1] * world_size, scale)
				point := place * world_size
				actual, err := mln_style.world_mapping_unproject(&mercator, &point, scale, .Unwrapped)
				if !testing.expect(t, err == nil) do return
				testkit.expect_abs_diff_eq(t, latitude, actual.lat, epsilon = 1e-9)
				testkit.expect_abs_diff_eq(t, longitude, actual.lon, epsilon = 1e-9)
				coord := [1]mln_style.Crs_Lat_Lng{mln_style.CRS_LAT_LNG_INVALID}
				mln_style.world_mapping_lat_lngs_from_world(&mercator, {place}, coord[:])
				testkit.expect_abs_diff_eq(t, latitude, coord[0].latitude, epsilon = 1e-9)
				testkit.expect_abs_diff_eq(t, longitude, coord[0].longitude, epsilon = 1e-9)
			}
		}
	}
}

// A Mercator view keeps its center's offset and finds its center as the
// camera's closed forms do, and scales the heights it draws as `Projection`
// does, on the flat map and the globe.
@(test)
geo__world_test__a_mercator_view_keeps_its_center :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		globe: bool,
		zoom:  f64,
	}
	for c in ([]Case{{false, 1.7}, {false, 12.5}, {true, 3.5}, {true, 10.0}}) {
		globe, zoom := c.globe, c.zoom
		projection := view_projection_vertical_perspective() if globe else view_projection_mercator()
		defer view_projection_destroy(&projection)
		for latitude in ([]f64{-79.5, -33.8688, 0.0, 10.0, 37.7749, 79.5}) {
			for longitude in ([]f64{-200.0, -122.4194, 151.2093}) {
				at := [3]f64{latitude, longitude, zoom}
				location := ll(latitude, longitude)
				camera := CAMERA_DEFAULT
				camera.center = location
				camera.zoom = zoom
				camera.fov = 36.87
				map_view := Map_View {
					camera = camera,
					extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
					viewport = VIEWPORT_DEFAULT,
					projection = view_projection_clone(&projection),
				}
				defer map_view_destroy(&map_view)
				view, err := map_view_to_view(&map_view)
				if !testing.expect(t, err == nil) do return
				defer view_destroy(&view)
				testing.expect_value(t, view_is_globe(&view), globe)
				x, y := center_offset(&location, zoom_scale(zoom))
				assert_close(t, x, view_x(&view), zoom_scale(zoom) * mln_style.TILE_SIZE_D, "x", at)
				assert_close(t, y, view_y(&view), zoom_scale(zoom) * mln_style.TILE_SIZE_D, "y", at)
				actual := view_center(&view, .Unwrapped)
				testkit.expect_abs_diff_eq(t, latitude, actual.lat, epsilon = 1e-12)
				testkit.expect_abs_diff_eq(t, longitude, actual.lon, epsilon = 1e-12)
				on_the_meridian := ll(latitude, 0.0)
				meters :=
					mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &on_the_meridian) /
					world_size(math.pow(f64(2.0), view_zoom(&view)))
				assert_close(t, meters, view_meters_per_pixel(&view), 0.0, "meters per pixel", at)
			}
		}
	}
}

@(test)
geo__world_test__mappings_are_equal_when_they_are_the_same_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := identity()
	defer mln_style.world_mapping_destroy(&a)
	a_clone := mln_style.world_mapping_clone(&a)
	defer mln_style.world_mapping_destroy(&a_clone)
	testing.expect(t, mln_style.world_mapping_equal(a, a_clone))
	another := identity()
	defer mln_style.world_mapping_destroy(&another)
	testing.expect(t, !mln_style.world_mapping_equal(a, another))
	testing.expect(t, !mln_style.world_mapping_equal(a, mln_style.World_Mapping{}))
	testing.expect(t, mln_style.world_mapping_equal(mln_style.World_Mapping{}, mln_style.World_Mapping{}))
}

@(test)
geo__world_test__spherical_ground_scale_handles_narrow_invertible_band_and_isolated_points :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Invertible only in y ∈ [0.0, 0.18] (world y ∈ [0.499, 0.500], 0.001 tall).
	inverse :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
		if position.y >= 0.0 && position.y <= 0.18 {
			return position
		}
		return math.nan_f64()
	}
	narrow_band := mapping(crs("test:narrow-band", {call = same}, {call = inverse}, {-90.0, 90.0}, 180.0))
	defer mln_style.world_mapping_destroy(&narrow_band)
	earth := mln_style.DISTANCE_METRIC_EARTH
	spherical, ok := earth.(mln_style.Distance_Metric_Spherical)
	if !testing.expect(t, ok) do return
	radius_m := spherical.radius_m
	expected := f64(180.0) * (f64(math.PI) / f64(180.0)) * radius_m
	// A 0.195 world-unit step from y = 0 (world y = 0.5) overshoots the 0.001
	// band for the first 8 halvings, so probing must continue until in-domain.
	actual := mln_style.world_mapping_ground_meters_per_world_unit(
		&narrow_band,
		mln_style.Crs_Lat_Lng{0.0, 0.0},
		{0.0, -0.195},
	)
	testkit.expect_relative_eq(t, expected, actual, max_relative = 1e-9)

	// An isolated invertible point with no invertible neighbor returns NaN.
	isolated_inverse :: proc(env: rawptr, position: [2]f64) -> [2]f64 {
		if position.x == 0.0 && position.y == 0.0 {
			return {0.0, 0.0}
		}
		return math.nan_f64()
	}
	isolated := mapping(crs("test:isolated-point", {call = same}, {call = isolated_inverse}, {-90.0, 90.0}, 180.0))
	defer mln_style.world_mapping_destroy(&isolated)
	testing.expect(
		t,
		math.is_nan(
			mln_style.world_mapping_ground_meters_per_world_unit(
				&isolated,
				mln_style.Crs_Lat_Lng{0.0, 0.0},
				{0.0, -0.1},
			),
		),
	)

	// Wrapping projection stepped across the x = 0 seam measures in a common world copy.
	wrap_crs := crs("test:wrap-seam", {call = same}, {call = same}, {-180.0, 90.0}, 360.0)
	wrap_crs.valid_bounds = mln_style.Crs_Bounds{mln_style.Crs_Point{-180.0, -90.0}, mln_style.Crs_Point{180.0, 90.0}}
	wrap_crs.wraps = true
	wrap_world := mapping(wrap_crs)
	defer mln_style.world_mapping_destroy(&wrap_world)
	wrap_expected := f64(360.0) * (f64(math.PI) / f64(180.0)) * radius_m
	wrap_actual := mln_style.world_mapping_ground_meters_per_world_unit(
		&wrap_world,
		mln_style.Crs_Lat_Lng{0.0, -180.0},
		{-1e-4, 0.0},
	)
	testkit.expect_relative_eq(t, wrap_expected, wrap_actual, max_relative = 1e-6)
}

// The ground frame at `lat_lng`'s place in `world`.
ground_frame :: proc(world: ^mln_style.World_Mapping, lat, lng: f64) -> (frame: mln_style.Ground_Frame, ok: bool) {
	location := ll(lat, lng)
	place := mln_style.world_mapping_world_from_lat_lng(world, &location)
	frames: [1]Maybe(mln_style.Ground_Frame)
	mln_style.world_mapping_ground_frames(world, {place}, frames[:])
	return frames[0].?
}

// On Mercator, a meter spans the scale at the latitude in every direction:
// east right and north up the square.
@(test)
geo__world_test__a_mercator_ground_frame_is_the_scale_at_the_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator := mln_style.World_Mapping{}
	for latitude in ([]f64{0.0, 45.0, -60.0}) {
		location := ll(latitude, 0.0)
		per_meter := 1.0 / mln_style.world_mapping_height_meters_per_world_unit(&mln_style.mercator, &location)
		frame, has_frame := ground_frame(&mercator, latitude, 10.0)
		if !testing.expect(t, has_frame) do return
		testkit.expect_relative_eq(t, per_meter, frame.east[0], max_relative = 1e-12)
		testkit.expect_relative_eq(t, -per_meter, frame.north[1], max_relative = 1e-12)
		testing.expect_value(t, [2]f64{frame.east[1], frame.north[0]}, [2]f64{0.0, 0.0})
	}
}

// In a projection that stretches parallels, a meter east spans more of the
// world than a meter north: an equirectangular parallel at 60° is half as long
// as its meridian, on the sphere of its distance metric. Poles have no frame
// even when they map to a line rather than a point.
@(test)
geo__world_test__an_equirectangular_ground_frame_stretches_east_with_the_latitude :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := equirectangular()
	defer mln_style.world_mapping_destroy(&world)
	half_meridian := f64(math.PI) * f64(6_371_008.8)
	Case :: struct {
		latitude, stretch: f64,
	}
	for c in ([]Case{{0.0, 1.0}, {60.0, 2.0}}) {
		frame, has_frame := ground_frame(&world, c.latitude, 20.0)
		if !testing.expect(t, has_frame) do return
		testkit.expect_relative_eq(t, c.stretch / half_meridian, frame.east[0], max_relative = 1e-6)
		testkit.expect_relative_eq(t, -1.0 / half_meridian, frame.north[1], max_relative = 1e-6)
		testkit.expect_abs_diff_eq(t, 0.0, frame.east[1])
		testkit.expect_abs_diff_eq(t, 0.0, frame.north[0])
	}
	expect_absent(t, ground_frame(&world, 90.0, 20.0))
	expect_absent(t, ground_frame(&world, -90.0, 20.0))
}

// Around a pole, north points at the pole from wherever the place is, and a
// conformal projection keeps east square to it and as long.
@(test)
geo__world_test__a_polar_ground_frame_points_north_at_the_pole :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := mapping(north_polar_stereographic("test:north-polar"))
	defer mln_style.world_mapping_destroy(&world)
	pole_location := ll(90.0, 0.0)
	pole := mln_style.world_mapping_world_from_lat_lng(&world, &pole_location)
	for longitude in ([]f64{-135.0, -45.0, 0.0, 60.0, 170.0}) {
		location := ll(75.0, longitude)
		place := mln_style.world_mapping_world_from_lat_lng(&world, &location)
		frame, has_frame := ground_frame(&world, 75.0, longitude)
		if !testing.expect(t, has_frame) do return
		toward_pole := pole - place
		north, east := frame.north, frame.east
		cross := north[0] * toward_pole[1] - north[1] * toward_pole[0]
		along := north[0] * toward_pole[0] + north[1] * toward_pole[1]
		testing.expectf(t, along > 0.0, "%v", longitude)
		testkit.expect_abs_diff_eq(
			t,
			0.0,
			cross / (support.hypot(north[0], north[1]) * support.hypot(toward_pole[0], toward_pole[1])),
			epsilon = 1e-6,
		)
		testkit.expect_abs_diff_eq(
			t,
			0.0,
			east[0] * north[0] + east[1] * north[1],
			epsilon = 1e-6 * support.powi(support.hypot(north[0], north[1]), 2),
		)
		testkit.expect_relative_eq(
			t,
			support.hypot(east[0], east[1]),
			support.hypot(north[0], north[1]),
			max_relative = 1e-6,
		)
		// East is a quarter turn clockwise from north on the map, with y down.
		testing.expectf(t, north[0] * east[1] - north[1] * east[0] > 0.0, "%v", longitude)
	}
	// At the exact pole, polar stereographic is smooth: ground_frames falls back
	// to a right-handed, grid-aligned metric frame matching the polar scale.
	pole_frame, has_pole_frame := ground_frame(&world, 90.0, 0.0)
	if !testing.expect(t, has_pole_frame) do return
	near_pole, has_near_pole := ground_frame(&world, 89.99, 0.0)
	if !testing.expect(t, has_near_pole) do return
	near_scale := support.hypot(near_pole.north[0], near_pole.north[1])
	testkit.expect_relative_eq(t, near_scale, pole_frame.east[0], max_relative = 1e-4)
	testkit.expect_relative_eq(t, -near_scale, pole_frame.north[1], max_relative = 1e-4)
	testing.expect_value(t, [2]f64{pole_frame.east[1], pole_frame.north[0]}, [2]f64{0.0, 0.0})
}

// On a plane, a meter spans the same in every direction: one over the
// world's width in meters.
@(test)
geo__world_test__a_planar_ground_frame_measures_in_crs_meters :: proc(t: ^testing.T) {
	testkit.begin(t)
	floor_crs := crs("test:floor-frame", {call = same}, {call = same}, {0.0, 200.0}, 200.0)
	floor_crs.meters_per_unit = 0.3048
	floor_crs.distance_metric = mln_style.Distance_Metric_Planar{}
	floor := mapping(floor_crs)
	defer mln_style.world_mapping_destroy(&floor)
	per_meter := f64(1.0) / (f64(200.0) * f64(0.3048))
	frame, has_frame := ground_frame(&floor, 50.0, 30.0)
	if !testing.expect(t, has_frame) do return
	testkit.expect_relative_eq(t, per_meter, frame.east[0], max_relative = 1e-9)
	testkit.expect_relative_eq(t, -per_meter, frame.north[1], max_relative = 1e-9)
}

// A place where the projection has no location of its own has no frame.
@(test)
geo__world_test__a_place_without_a_location_has_no_ground_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	world := mapping(disc("test:disc-frame"))
	defer mln_style.world_mapping_destroy(&world)
	frames := [1]Maybe(mln_style.Ground_Frame){mln_style.Ground_Frame{east = {1.0, 0.0}, north = {0.0, -1.0}}}
	mln_style.world_mapping_ground_frames(&world, {{0.99, 0.99}}, frames[:])
	testing.expect(t, frames[0] == nil)
}

// A tile's frames are the world's in the tile's units.
@(test)
geo__world_test__tile_ground_frames_are_in_the_tiles_units :: proc(t: ^testing.T) {
	testkit.begin(t)
	mercator := mln_style.World_Mapping{}
	tile := mln_style.canonical_tile_id_make(3, 4, 2)
	point := [2]i16{4096, 2048}
	place := [2]f64{(4.0 + 0.5) / 8.0, (2.0 + 0.25) / 8.0}
	frames: [1]Maybe(mln_style.Ground_Frame)
	mln_style.world_mapping_ground_frames(&mercator, {place}, frames[:])
	world, has_world := frames[0].?
	if !testing.expect(t, has_world) do return
	tile_frames := mln_style.world_mapping_tile_ground_frames(&mercator, &tile, {point})
	defer delete(tile_frames, context.allocator)
	tile_frame, has_tile_frame := tile_frames[0].?
	if !testing.expect(t, has_tile_frame) do return
	testkit.expect_relative_eq(t, world.east[0] * 8.0 * 8192.0, tile_frame.east[0], max_relative = 1e-12)
	testkit.expect_relative_eq(t, world.north[1] * 8.0 * 8192.0, tile_frame.north[1], max_relative = 1e-12)

	single, has_single := mln_style.world_mapping_tile_ground_frame(&mercator, &tile, {4096.0, 2048.0})
	if !testing.expect(t, has_single) do return
	testkit.expect_relative_eq(t, tile_frame.east[0], single.east[0], max_relative = 1e-12)
	testkit.expect_relative_eq(t, tile_frame.north[1], single.north[1], max_relative = 1e-12)

	// High zoom levels do not shift-overflow.
	deep := mln_style.canonical_tile_id_make(32, 0, 0)
	_, has_deep := mln_style.world_mapping_tile_ground_frame(&mercator, &deep, {0.0, 0.0})
	testing.expect(t, has_deep)
}
