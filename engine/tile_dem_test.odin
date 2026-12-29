#+test
#+private file
package mln_engine

import "core:testing"
import mln_style "mln:style"
import "mln:support/testkit"

MAPBOX :: mln_style.Raster_Encoding_Mapbox{}
TERRARIUM :: mln_style.Raster_Encoding_Terrarium{}

@(test)
tile__dem__dem_test__mapbox_decodes_its_extremes_exactly :: proc(t: ^testing.T) {
	testkit.begin(t)
	unpack := dem_unpack_of(MAPBOX)
	testing.expect_value(t, dem_unpack_decode(&unpack, {0, 0, 0, 255}), -10_000.0)
	testing.expect_value(t, dem_unpack_decode(&unpack, {255, 255, 255, 255}), 1_667_721.5)
	// 65536 + 134 · 256 + 160 = 100000: sea level.
	testing.expect_value(t, dem_unpack_decode(&unpack, {1, 134, 160, 255}), 0.0)
	testing.expectf(t, dem_unpack_decode(&unpack, {1, 134, 170, 0}) == 1.0, "alpha is ignored")
}

@(test)
tile__dem__dem_test__terrarium_decodes_its_extremes_exactly :: proc(t: ^testing.T) {
	testkit.begin(t)
	unpack := dem_unpack_of(TERRARIUM)
	testing.expect_value(t, dem_unpack_decode(&unpack, {0, 0, 0, 255}), -32_768.0)
	testing.expect_value(t, dem_unpack_decode(&unpack, {255, 255, 255, 255}), f32(8_388_607.0) / f32(256.0))
	testing.expect_value(t, dem_unpack_decode(&unpack, {128, 0, 0, 255}), 0.0)
	testing.expect_value(t, dem_unpack_decode(&unpack, {128, 0, 128, 255}), 0.5)
	testing.expect_value(t, dem_unpack_decode(&unpack, {127, 255, 0, 255}), -1.0)
}

// Every Terrarium texel decodes to its exact value: the sum is an integer
// below 2^24 and the scale a power of two.
@(test)
tile__dem__dem_test__terrarium_decodes_every_texel_exactly :: proc(t: ^testing.T) {
	testkit.begin(t)
	unpack := dem_unpack_of(TERRARIUM)
	for r in 0 ..= 255 {
		for g := 0; g <= 255; g += 15 {
			for b in ([]u8{0, 1, 127, 128, 254, 255}) {
				exact := (f64(r) * 256.0 + f64(g) + f64(b) / 256.0) - 32_768.0
				got := f64(dem_unpack_decode(&unpack, {u8(r), u8(g), b, 255}))
				testing.expectf(t, got == exact, "%v %v %v: got %v, want %v", r, g, b, got, exact)
			}
		}
	}
}

// A Mapbox height is the exact integer sum, scaled once.
@(test)
tile__dem__dem_test__mapbox_rounds_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	unpack := dem_unpack_of(MAPBOX)
	for r in ([]u8{0, 1, 100, 200, 255}) {
		for g in ([]u8{0, 1, 128, 255}) {
			for b in ([]u8{0, 1, 128, 255}) {
				sum := i32(r) * 65536 + i32(g) * 256 + i32(b) - 100_000
				got := dem_unpack_decode(&unpack, {r, g, b, 255})
				testing.expectf(t, got == f32(sum) * 0.1, "%v %v %v: got %v, want %v", r, g, b, got, f32(sum) * 0.1)
			}
		}
	}
}

@(test)
tile__dem__dem_test__custom_decodes_with_its_factors :: proc(t: ^testing.T) {
	testkit.begin(t)
	encoding := mln_style.Raster_Encoding_Custom {
		red_factor   = 100.0,
		green_factor = 10.0,
		blue_factor  = 0.5,
		base_shift   = 1000.0,
	}
	unpack := dem_unpack_of(encoding)
	testing.expect_value(t, dem_unpack_decode(&unpack, {10, 20, 30, 255}), 215.0)
}

// A DEM whose texels are a plane in pixel coordinates, `100·x + 10·y` at
// pixel (x, y), so that bilinear interpolation reads the plane exactly.
plane :: proc(x, y: u32) -> f32 {
	return 100.0 * (f32(x) - 2.0) + 10.0 * (f32(y) - 2.0)
}

// Samples interpolate between cell centres: at uv 0 the sample is half a
// pixel before the first pixel's centre, between it and the border.
@(test)
tile__dem__dem_test__samples_between_cell_centres :: proc(t: ^testing.T) {
	testkit.begin(t)
	at :: proc(uv: [2]f32) -> f32 {
		return sample(2, DEM_COORDS_OWN, uv, plane)
	}
	testing.expect_value(t, at({0.0, 0.0}), -55.0)
	testing.expect_value(t, at({0.75, 0.25}), 100.0)
	// The sample is the raw elevation; the caller applies exaggeration.
	testing.expect_value(t, at({0.5, 0.5}), 55.0)
}

// A tile samples the sub-rect of an ancestor's DEM that it covers: the
// centre of tile 2/3/3 in its parent 1/1/1's DEM of 4 pixels is at pixel
// 2.5.
@(test)
tile__dem__dem_test__samples_an_ancestors_sub_rect :: proc(t: ^testing.T) {
	testkit.begin(t)
	coords := Dem_Coords {
		scale  = 0.5,
		offset = {0.5, 0.5},
	}
	testing.expect_value(t, sample(4, coords, {0.5, 0.5}, plane), 275.0)
}

@(test)
tile__dem__dem_test__samples_pixel_centres_exactly :: proc(t: ^testing.T) {
	testkit.begin(t)
	DIM :: u32(4)
	texel :: proc(x, y: u32) -> f32 {
		return f32(x * 7 + y * 13)
	}
	for i in 0 ..< DIM {
		for j in 0 ..< DIM {
			uv := [2]f32{(f32(i) + 0.5) / f32(DIM), (f32(j) + 0.5) / f32(DIM)}
			got := sample(DIM, DEM_COORDS_OWN, uv, texel)
			want := texel(i + 2, j + 2)
			testing.expectf(t, got == want, "pixel %v %v: got %v, want %v", i, j, got, want)
		}
	}
}

// At the tile's edges the sample is halfway to the inner border texel, which
// the neighbour's edge fills.
@(test)
tile__dem__dem_test__edges_read_the_border :: proc(t: ^testing.T) {
	testkit.begin(t)
	DIM :: u32(4)
	// Every texel is 0 but the border's, which are 8.
	texel :: proc(x, y: u32) -> f32 {
		return 8.0 if x < 2 || y < 2 || x >= DIM + 2 || y >= DIM + 2 else 0.0
	}
	at :: proc(uv: [2]f32) -> f32 {
		return sample(DIM, DEM_COORDS_OWN, uv, texel)
	}
	testing.expect_value(t, at({0.0, 0.5}), 4.0)
	testing.expect_value(t, at({1.0, 0.5}), 4.0)
	testing.expect_value(t, at({0.5, 0.0}), 4.0)
	testing.expect_value(t, at({0.5, 1.0}), 4.0)
	// At a corner three of the four taps are border texels.
	testing.expect_value(t, at({0.0, 0.0}), 6.0)
	testing.expect_value(t, at({1.0, 1.0}), 6.0)
}

// Taps past the bordered texels clamp to them.
@(test)
tile__dem__dem_test__taps_clamp_to_the_border :: proc(t: ^testing.T) {
	testkit.begin(t)
	seen := make([dynamic][2]u32)
	defer delete(seen)
	texel :: proc(x, y: u32, seen: ^[dynamic][2]u32) -> f32 {
		append(seen, [2]u32{x, y})
		return 0.0
	}
	for uv in ([][2]f32{{-1.0, -1.0}, {2.0, 2.0}, {1.0, 1.0}, {0.0, 0.0}}) {
		sample(4, DEM_COORDS_OWN, uv, texel, &seen)
	}
	all := true
	for tap in seen {
		all &&= tap.x <= 7 && tap.y <= 7
	}
	testing.expectf(t, all, "%v", seen)
}

@(test)
tile__dem__dem_test__no_dem_is_flat :: proc(t: ^testing.T) {
	testkit.begin(t)
	height := sample(0, DEM_COORDS_OWN, {0.5, 0.5}, proc(x, y: u32) -> f32 {panic("no texels")})
	testing.expect_value(t, height, 0.0)
}
