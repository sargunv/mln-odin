#+test
#+private file
package mln_engine

import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// `function.called_for(distance)` of a function that a call returned.
called_for :: proc(function: Tile_Zoom_Function, distance: f64) -> f64 {
	function := function
	return tile_zoom_function_called_for(&function, distance)
}

// `function.zoom_for(distance)` of a function that a call returned.
zoom_for :: proc(function: Tile_Zoom_Function, distance: f64) -> f64 {
	function := function
	return tile_zoom_function_zoom_for(&function, distance)
}

// The culling allowance covers the content the source is known to
// hold at any pitch; near the horizon it grows to the tallest feature
// a tile might hold, and it starts from the elevation under the center.
@(test)
tile_store__tile_lod__tests__the_culling_allowance_covers_known_content_and_grows_toward_the_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	allowance :: proc(pitch, center, content: f64) -> f64 {
		FOV :: f64(36.869_897_645_844_02)
		return elevation_for_tile_culling(pitch, FOV, center, content)
	}
	testkit.expect_abs_diff_eq(t, allowance(0.0, 0.0, 0.0), 0.0)
	testkit.expect_abs_diff_eq(t, allowance(50.0, 0.0, 0.0), 0.0)
	rising := [3]f64{allowance(60.0, 0.0, 0.0), allowance(65.0, 0.0, 0.0), allowance(70.0, 0.0, 0.0)}
	testing.expectf(
		t,
		0.0 < rising[0] && rising[0] < rising[1] && rising[1] < rising[2] && rising[2] < 500.0,
		"%v",
		rising,
	)
	testkit.expect_abs_diff_eq(t, allowance(85.0, 0.0, 0.0), 500.0)

	testkit.expect_abs_diff_eq(t, allowance(0.0, 0.0, 40.0), 40.0)
	testkit.expect_abs_diff_eq(t, allowance(50.0, 1200.0, 40.0), 1240.0)
	testkit.expect_abs_diff_eq(t, allowance(70.0, 0.0, 40.0), rising[2])
	testkit.expect_abs_diff_eq(t, allowance(70.0, 0.0, 900.0), 900.0)
	testkit.expect_abs_diff_eq(t, allowance(85.0, 0.0, 300.0), 500.0)
}

// A tile keeps the center's zoom while its size on screen calls for
// one within the tolerance of it, and past that loads the tolerance
// nearer the center's zoom than the one it calls for, finer or coarser.
@(test)
tile_store__tile_lod__tests__a_tile_keeps_the_centers_zoom_within_the_tolerance :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A camera 100 above its center, looking straight down.
	zoom :: proc(tolerance: f64) -> Tile_Zoom_Function {
		return tile_zoom_function_make(36.87, tolerance, 10.0, 100.0, 100.0)
	}
	// The zooms for `distances` at `tolerance`.
	zooms_for :: proc(tolerance: f64, distances: [3]f64) -> (zooms: [3]f64) {
		for distance, i in distances {
			zooms[i] = zoom_for(zoom(tolerance), distance)
		}
		return zooms
	}
	// Tiles under the camera, a little way off, and far off.
	under, near, far := f64(0.0), f64(100.0), f64(1600.0)
	distances := [3]f64{under, near, far}
	called: [3]f64
	for distance, i in distances {
		called[i] = called_for(zoom(0.0), distance)
	}
	testing.expectf(t, called[0] > 10.0 && called[1] > 9.0 && called[2] < 5.0, "%v", called)

	testing.expect_value(t, zooms_for(0.0, distances), called)
	testing.expect_value(t, zoom_for(zoom(1.0), under), 10.0)
	testing.expect_value(t, zoom_for(zoom(1.0), near), 10.0)
	testkit.expect_abs_diff_eq(t, zoom_for(zoom(1.0), far), called[2] + 1.0, epsilon = 1e-12)
	testing.expect_value(t, zooms_for(math.INF_F64, distances), [3]f64{10.0, 10.0, 10.0})
	// A tolerance that isn't one is none.
	testing.expect_value(t, zooms_for(math.nan_f64(), distances), called)
	testing.expect_value(t, zooms_for(-1.0, distances), called)

	// A camera 100 above its center and 1600 from it, looking toward
	// the horizon: the tile under it calls for a much finer zoom.
	low :: proc(tolerance: f64) -> Tile_Zoom_Function {
		return tile_zoom_function_make(36.87, tolerance, 10.0, 100.0, 1600.0)
	}
	testing.expect(t, called_for(low(0.0), under) > 13.0)
	testkit.expect_abs_diff_eq(t, zoom_for(low(2.0), under), called_for(low(0.0), under) - 2.0, epsilon = 1e-12)
}

@(test)
tile_store__tile_lod__tests__a_level_camera_over_the_tile_it_is_in_gets_a_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	// At pitch = 90°, camera_coord.z == center_coord.z (distance_z == 0.0)
	// on platforms whose trig leaves no residual, and the root tile contains
	// the camera (distance_to_tile_2d == 0.0).
	zoom :: proc(tolerance: f64) -> Tile_Zoom_Function {
		return tile_zoom_function_make(36.87, tolerance, 13.0, 0.0, 1e-4)
	}
	desired := called_for(zoom(0.0), 0.0)
	testing.expectf(t, !math.is_nan(desired) && desired >= 13.0, "desired zoom: %v", desired)
	// The tile calls for an infinite zoom: any tolerance leaves it one,
	// but an infinite tolerance, which keeps the center's.
	testing.expect(t, zoom_for(zoom(2.5), 0.0) >= 13.0)
	testing.expect_value(t, zoom_for(zoom(math.INF_F64), 0.0), 13.0)
}

@(test)
tile_store__tile_lod__tests__globe_tiles_apply_the_views_latitude_offset_at_any_finite_tolerance :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	zoom :: proc(tolerance: f64) -> Tile_Zoom_Function {
		return tile_zoom_function_make(36.87, tolerance, 10.0, 1.0, 1.0)
	}
	for offset in ([]f64{-1.5, -0.05, 0.05, 0.25, 2.0}) {
		held := zoom(2.5)
		testing.expect_value(t, tile_zoom_function_zoom_for_sphere(&held, 1.0, 1.0, offset), 10.0 + offset)
		level := zoom(math.INF_F64)
		testing.expect_value(t, tile_zoom_function_zoom_for_sphere(&level, 1.0, 1.0, offset), 10.0)
	}
}

// Values that the oracle wrote (testdata/engine-tile-store-02/README.md).
@(test)
port__tile_store__tile_lod__golden :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/engine-tile-store-02/tile_lod.tsv")
	text, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(text)
	rest := string(text)
	rows := 0
	for line in strings.split_lines_iterator(&rest) {
		if strings.has_prefix(line, "#") {
			continue
		}
		rows += 1
		v: [17]f64
		columns := line
		for &value in v {
			word, _ := strings.split_iterator(&columns, "\t")
			bits, ok := strconv.parse_u64_of_base(word, 16)
			testing.expectf(t, ok, "row %d: %s", rows, word)
			value = transmute(f64)bits
		}
		fov, tolerance, zoom, distance_z, distance_3d := v[0], v[1], v[2], v[3], v[4]
		distance_2d, tile_3d, cos_incidence, latitude_offset := v[5], v[6], v[7], v[8]
		pitch, center, content := v[9], v[10], v[11]
		f := tile_zoom_function_make(fov, tolerance, zoom, distance_z, distance_3d)
		expect_bits(t, rows, "called_for", tile_zoom_function_called_for(&f, distance_2d), v[12])
		expect_bits(
			t,
			rows,
			"perspective_offset",
			tile_zoom_function_perspective_offset(&f, tile_3d, cos_incidence),
			v[13],
		)
		expect_bits(t, rows, "zoom_for", tile_zoom_function_zoom_for(&f, distance_2d), v[14])
		expect_bits(
			t,
			rows,
			"zoom_for_sphere",
			tile_zoom_function_zoom_for_sphere(&f, tile_3d, cos_incidence, latitude_offset),
			v[15],
		)
		expect_bits(t, rows, "elevation", elevation_for_tile_culling(pitch, fov, center, content), v[16])
	}
	testing.expect_value(t, rows, 400)
}

// Equal bit for bit, every NaN equal to every NaN.
expect_bits :: proc(t: ^testing.T, row: int, what: string, found, expected: f64) {
	same := testkit.golden_float(found, expected) || (found != found && expected != expected)
	testing.expectf(t, same, "row %d, %s: %v, not %v", row, what, found, expected)
}

// The zooms of 20,000 random functions, whose views pitch up to the horizon,
// are the oracle's to the bit. The hash is what it printed.
@(test)
port__tile_store__tile_lod__random_views_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	below :: proc(r: ^u64, n: u64) -> u64 {
		r^ ~= r^ << 13
		r^ ~= r^ >> 7
		r^ ~= r^ << 17
		return (r^ >> 20) % n
	}
	number :: proc(r: ^u64, lo, hi: f64) -> f64 {
		_ = below(r, 1)
		return lo + f64(r^ >> 11) / f64(u64(1) << 53) * (hi - lo)
	}
	// FNV-1a.
	hash :: proc(h: ^u64, value: f64) {
		bits := 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value
		for i in uint(0) ..< 8 {
			h^ = (h^ ~ (bits >> (8 * i) & 0xff)) * 0x100000001b3
		}
	}
	h := u64(0xcbf29ce484222325)
	r := u64(0x0fed_cba9_8765_4321)
	for _ in 0 ..< 20_000 {
		fov := number(&r, 1.0, 150.0)
		tolerance := 0.0 if below(&r, 2) == 0 else number(&r, -1.0, 4.0)
		zoom := number(&r, 0.0, 20.0)
		distance_3d := number(&r, 0.001, 10.0)
		// The camera's height, a tenth over its distance now and then.
		height := 1.1 if below(&r, 8) == 0 else math.cos(number(&r, 0.0, 90.0) * math.PI / 180.0)
		f := tile_zoom_function_make(fov, tolerance, zoom, distance_3d * height, distance_3d)
		hash(&h, tile_zoom_function_zoom_for(&f, number(&r, 0.0, 200.0)))
		distance := number(&r, 0.001, 100.0)
		cos_incidence := number(&r, 0.0, 1.0)
		latitude_offset := number(&r, -2.0, 2.0)
		hash(&h, tile_zoom_function_zoom_for_sphere(&f, distance, cos_incidence, latitude_offset))
	}
	testing.expectf(t, testkit.golden_hash(h, 0x3d969d4e387afd01), "got %#16x", h)
}
