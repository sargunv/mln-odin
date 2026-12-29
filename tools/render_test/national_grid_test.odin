#+test
#+private file
package mln_tools_render_test

// The worked examples of Ordnance Survey's "A Guide to Coordinate Systems in
// Great Britain", V3.6 (2020), and the registered projection's round trips.

import "core:c/libc"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

degrees :: proc(whole_degrees, minutes, seconds: f64) -> f64 {
	return whole_degrees + minutes / 60.0 + seconds / 3600.0
}

MILLIMETER :: f64(1e-3)

// The guide gives angles to 0.0001 arc seconds, so they are good to half of
// that.
GUIDE_ANGLE_TOLERANCE :: f64(0.00005) / f64(3600.0)

@(test)
national_grid__tests__projects_the_guides_transverse_mercator_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	projection := NATIONAL_GRID_PROJECTION
	easting, northing := expand_values(
		transverse_mercator_forward(&projection, degrees(52.0, 39.0, 27.2531), degrees(1.0, 43.0, 4.5177)),
	)
	testkit.expect_abs_diff_eq(t, 651_409.903, easting, epsilon = MILLIMETER)
	testkit.expect_abs_diff_eq(t, 313_177.270, northing, epsilon = MILLIMETER)
}

@(test)
national_grid__tests__unprojects_the_guides_transverse_mercator_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	projection := NATIONAL_GRID_PROJECTION
	latitude, longitude := expand_values(transverse_mercator_inverse(&projection, 651_409.903, 313_177.270))
	testkit.expect_abs_diff_eq(t, degrees(52.0, 39.0, 27.2531), latitude, epsilon = GUIDE_ANGLE_TOLERANCE)
	testkit.expect_abs_diff_eq(t, degrees(1.0, 43.0, 4.5177), longitude, epsilon = GUIDE_ANGLE_TOLERANCE)

	easting, northing := expand_values(transverse_mercator_forward(&projection, latitude, longitude))
	testkit.expect_abs_diff_eq(t, 651_409.903, easting, epsilon = MILLIMETER)
	testkit.expect_abs_diff_eq(t, 313_177.270, northing, epsilon = MILLIMETER)
}

@(test)
national_grid__tests__transforms_the_guides_helmert_example :: proc(t: ^testing.T) {
	testkit.begin(t)
	position := Lat_Lng_Height {
		latitude  = degrees(53.0, 36.0, 43.1653),
		longitude = -degrees(1.0, 39.0, 51.9920),
		height    = 299.800,
	}
	etrs89 := cartesian_from_lat_lng_height(GRS80, position)
	testkit.expect_abs_diff_eq(t, 3_790_644.900, etrs89[0], epsilon = MILLIMETER)
	testkit.expect_abs_diff_eq(t, -110_149.210, etrs89[1], epsilon = MILLIMETER)
	testkit.expect_abs_diff_eq(t, 5_111_482.970, etrs89[2], epsilon = MILLIMETER)

	etrs89_to_osgb36 := ETRS89_TO_OSGB36
	osgb36 := helmert_apply(&etrs89_to_osgb36, etrs89)
	testkit.expect_abs_diff_eq(t, 3_790_269.549, osgb36[0], epsilon = MILLIMETER)
	testkit.expect_abs_diff_eq(t, -110_038.064, osgb36[1], epsilon = MILLIMETER)
	testkit.expect_abs_diff_eq(t, 5_111_050.261, osgb36[2], epsilon = MILLIMETER)

	on_airy := lat_lng_height_from_cartesian(AIRY_1830, osgb36)
	testkit.expect_abs_diff_eq(t, degrees(53.0, 36.0, 42.2972), on_airy.latitude, epsilon = GUIDE_ANGLE_TOLERANCE)
	testkit.expect_abs_diff_eq(t, -degrees(1.0, 39.0, 46.5416), on_airy.longitude, epsilon = GUIDE_ANGLE_TOLERANCE)
	testkit.expect_abs_diff_eq(t, 249.950, on_airy.height, epsilon = MILLIMETER)

	projection := NATIONAL_GRID_PROJECTION
	easting, northing := expand_values(transverse_mercator_forward(&projection, on_airy.latitude, on_airy.longitude))
	testkit.expect_abs_diff_eq(t, 422_297.792, easting, epsilon = MILLIMETER)
	testkit.expect_abs_diff_eq(t, 412_878.741, northing, epsilon = MILLIMETER)
}

// The example's point is 299.8 m up, and the registered projection converts
// at sea level, which moves the point 6 mm.
@(test)
national_grid__tests__the_registered_projection_converts_the_helmert_example_at_sea_level :: proc(t: ^testing.T) {
	testkit.begin(t)
	centimeter := 1e-2
	crs := national_grid("EPSG:27700")
	defer mln_style.crs_destroy(&crs)
	coord := [1]mln_style.Crs_Lat_Lng {
		mln_style.Crs_Lat_Lng{degrees(53.0, 36.0, 43.1653), -degrees(1.0, 39.0, 51.9920)},
	}
	position: [1]mln_style.Crs_Point
	mln_style.crs_converter_forward(crs.converter, coord[:], position[:])
	testkit.expect_abs_diff_eq(t, 422_297.792, position[0].x, epsilon = centimeter)
	testkit.expect_abs_diff_eq(t, 412_878.741, position[0].y, epsilon = centimeter)

	back: [1]mln_style.Crs_Lat_Lng
	mln_style.crs_converter_inverse(crs.converter, position[:], back[:])
	again: [1]mln_style.Crs_Point
	mln_style.crs_converter_forward(crs.converter, back[:], again[:])
	testkit.expect_abs_diff_eq(t, position[0].x, again[0].x, epsilon = centimeter)
	testkit.expect_abs_diff_eq(t, position[0].y, again[0].y, epsilon = centimeter)
}

// A camera move takes its anchor to lat/lng and back on every step, so any
// gap between the two adds up over a pinch: both round trips meet within a
// micrometer over Great Britain on the grid, every 50 km.
@(test)
national_grid__tests__the_registered_projections_inverse_undoes_its_forward :: proc(t: ^testing.T) {
	testkit.begin(t)
	micrometer := 1e-6
	meters_per_degree := mln_style.EARTH_RADIUS_M * RADIANS_PER_DEGREE
	crs := national_grid("EPSG:27700")
	defer mln_style.crs_destroy(&crs)
	max_easting, max_northing, step := 700_000.0, 1_250_000.0, 50_000.0
	positions := make([dynamic]mln_style.Crs_Point)
	defer delete(positions)
	for column := i32(0); f64(column) * step <= max_easting; column += 1 {
		for row := i32(0); f64(row) * step <= max_northing; row += 1 {
			append(&positions, mln_style.Crs_Point{f64(column) * step, f64(row) * step})
		}
	}
	coords := make([]mln_style.Crs_Lat_Lng, len(positions))
	defer delete(coords)
	agains := make([]mln_style.Crs_Point, len(positions))
	defer delete(agains)
	coords_again := make([]mln_style.Crs_Lat_Lng, len(positions))
	defer delete(coords_again)
	mln_style.crs_converter_inverse(crs.converter, positions[:], coords)
	mln_style.crs_converter_forward(crs.converter, coords, agains)
	mln_style.crs_converter_inverse(crs.converter, agains, coords_again)

	for position, i in positions {
		coord, again, coord_again := coords[i], agains[i], coords_again[i]
		at := at_text(position)
		testing.expect(t, libc.hypot(again.x - position.x, again.y - position.y) < micrometer, at)
		latitude := coord.latitude * RADIANS_PER_DEGREE
		east := (coord_again.longitude - coord.longitude) * math.cos(latitude)
		north := coord_again.latitude - coord.latitude
		testing.expect(t, libc.hypot(east, north) * meters_per_degree < micrometer, at)
	}
}

// "<easting> E <northing> N", in temp memory.
at_text :: proc(position: mln_style.Crs_Point) -> string {
	b := strings.builder_make(context.temp_allocator)
	support.write_rust_display_f64(&b, position.x)
	strings.write_string(&b, " E ")
	support.write_rust_display_f64(&b, position.y)
	strings.write_string(&b, " N")
	return strings.to_string(b)
}

// Replays testdata/national_grid.txt, the oracle's results
// (testdata/national_grid.md), and compares them by their bits.
@(test)
port__national_grid__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/national_grid.txt")
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	if !testing.expectf(t, read_err == nil, "%s: %v", path, read_err) do return
	crs := national_grid("EPSG:27700")
	defer mln_style.crs_destroy(&crs)
	etrs89_to_osgb36 := ETRS89_TO_OSGB36
	projection := NATIONAL_GRID_PROJECTION
	rows := make(map[string]int, context.temp_allocator)
	for line in strings.split_lines(strings.trim_suffix(string(data), "\n"), context.temp_allocator) {
		row := strings.fields(line, context.temp_allocator)
		input, expected: [6]f64
		input_count, expected_count := 0, 0
		in_output := false
		for field in row[1:] {
			if field == "=" {
				in_output = true
				continue
			}
			bits, parsed := strconv.parse_u64_of_base(field, 16)
			testing.expectf(t, parsed, "not a float's bits: %s", line)
			if in_output {
				expected[expected_count] = transmute(f64)bits
				expected_count += 1
			} else {
				input[input_count] = transmute(f64)bits
				input_count += 1
			}
		}
		rows[row[0]] += 1
		vector := input.xyz
		position := Lat_Lng_Height{input[0], input[1], input[2]}
		actual: [6]f64
		switch row[0] {
		case "cartesian_airy":
			actual[0], actual[1], actual[2] = expand_values(cartesian_from_lat_lng_height(AIRY_1830, position))
		case "cartesian_grs80":
			actual[0], actual[1], actual[2] = expand_values(cartesian_from_lat_lng_height(GRS80, position))
		case "lat_lng_height_airy":
			actual[0], actual[1], actual[2] = expand_values(lat_lng_height_from_cartesian(AIRY_1830, vector))
		case "lat_lng_height_grs80":
			actual[0], actual[1], actual[2] = expand_values(lat_lng_height_from_cartesian(GRS80, vector))
		case "helmert":
			actual[0], actual[1], actual[2] = expand_values(helmert_apply(&etrs89_to_osgb36, vector))
		case "tm_forward":
			actual[0], actual[1] = expand_values(transverse_mercator_forward(&projection, input[0], input[1]))
		case "tm_inverse":
			actual[0], actual[1] = expand_values(transverse_mercator_inverse(&projection, input[0], input[1]))
		case "crs":
			square := crs.tile_matrix_set
			south, north := expand_values(crs.latitude_range)
			actual = {square.origin.x, square.origin.y, square.extent_at_zoom0, south, north, crs.meters_per_unit}
		case "forward":
			point: [1]mln_style.Crs_Point
			coord := [1]mln_style.Crs_Lat_Lng{{input[0], input[1]}}
			mln_style.crs_converter_forward(crs.converter, coord[:], point[:])
			actual[0], actual[1] = point[0].x, point[0].y
		case "inverse":
			point := [1]mln_style.Crs_Point{{input[0], input[1]}}
			coord: [1]mln_style.Crs_Lat_Lng
			mln_style.crs_converter_inverse(crs.converter, point[:], coord[:])
			actual[0], actual[1] = coord[0].latitude, coord[0].longitude
		case:
			testing.expectf(t, false, "unknown row: %s", line)
		}
		for value, i in actual {
			testing.expectf(t, transmute(u64)value == transmute(u64)expected[i], "%s: got %v", line, actual)
		}
	}
	testing.expect_value(t, len(rows), 10)
	testing.expect_value(t, crs.name, "EPSG:27700")
}

// The converter's batches pair the elements in order and stop at the shorter
// slice.
@(test)
port__national_grid__batches_pair_their_elements_up_to_the_shorter_slice :: proc(t: ^testing.T) {
	testkit.begin(t)
	crs := national_grid("EPSG:27700")
	defer mln_style.crs_destroy(&crs)
	unset := mln_style.Crs_Point{-1.0, -1.0}
	coords := [3]mln_style.Crs_Lat_Lng{{50.0, -1.0}, {55.0, -3.0}, {58.0, -4.0}}
	points := [3]mln_style.Crs_Point{unset, unset, unset}
	mln_style.crs_converter_forward(crs.converter, coords[:2], points[:])
	for coord, i in coords[:2] {
		easting, northing := expand_values(easting_northing_from_wgs84(coord.latitude, coord.longitude))
		testing.expect_value(t, points[i], mln_style.Crs_Point{easting, northing})
	}
	testing.expect_value(t, points[2], unset)
	points[1] = unset
	mln_style.crs_converter_forward(crs.converter, coords[:], points[:1])
	testing.expect_value(t, points[1], unset)

	unset_coord := mln_style.Crs_Lat_Lng{-1.0, -1.0}
	points = {{100_000.0, 200_000.0}, {400_000.0, 500_000.0}, {300_000.0, 900_000.0}}
	coords = {unset_coord, unset_coord, unset_coord}
	mln_style.crs_converter_inverse(crs.converter, points[:2], coords[:])
	for point, i in points[:2] {
		latitude, longitude := expand_values(wgs84_from_easting_northing(point.x, point.y))
		testing.expect_value(t, coords[i], mln_style.Crs_Lat_Lng{latitude, longitude})
	}
	testing.expect_value(t, coords[2], unset_coord)
	coords[1] = unset_coord
	mln_style.crs_converter_inverse(crs.converter, points[:], coords[:1])
	testing.expect_value(t, coords[1], unset_coord)
}
