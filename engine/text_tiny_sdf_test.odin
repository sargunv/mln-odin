#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
text__tiny_sdf__tests__solid_and_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The scratch buffers of `transform_raster_to_sdf`.
	defer support.run_thread_destructors()
	{
		img := mln_style.bitmap_image_make(mln_style.Exclusive, {3, 3})
		defer mln_style.bitmap_image_destroy(&img)
		sdf := transform_raster_to_sdf(&img, 8.0, 0.25)
		defer mln_style.bitmap_image_destroy(&sdf)
		for v in sdf.data {
			testing.expect_value(t, v, 0)
		}
	}
	img := mln_style.bitmap_image_make(mln_style.Exclusive, {1, 1})
	defer mln_style.bitmap_image_destroy(&img)
	img.data[0] = 255
	sdf := transform_raster_to_sdf(&img, 8.0, 0.25)
	defer mln_style.bitmap_image_destroy(&sdf)
	testing.expectf(t, slice.equal(sdf.data[:], []u8{255}), "%v", sdf.data)
}

// The distance field by definition: each pixel's squared distance is
// the least, over every pixel, of the squared distance to it plus its
// own value. Returns memory from `allocator`.
brute_force :: proc(raster: ^mln_style.Alpha_Image, radius: f64, cutoff: f64, allocator := context.allocator) -> []u8 {
	grid :: proc(raster: ^mln_style.Alpha_Image, inside: bool) -> []f64 {
		values := make([dynamic]f64, 0, len(raster.data), context.temp_allocator)
		for alpha in raster.data {
			a := f64(alpha) / 255.0
			value: f64
			switch {
			case alpha == 255 && !inside, alpha == 0 && inside:
				value = 0.0
			case alpha == 0 && !inside, alpha == 255 && inside:
				value = math.INF_F64
			case !inside:
				value = support.powi(support.max_num(0.5 - a, 0.0), 2)
			case:
				value = support.powi(support.max_num(a - 0.5, 0.0), 2)
			}
			append(&values, value)
		}
		return values[:]
	}
	distance :: proc(grid: []f64, width: int, x, y: int) -> f64 {
		least := math.INF_F64
		for value, i in grid {
			dx, dy := f64(i % width) - f64(x), f64(i / width) - f64(y)
			least = support.min_num(least, dx * dx + dy * dy + value)
		}
		return math.sqrt(least)
	}
	width, height := int(raster.size.width), int(raster.size.height)
	outer, inner := grid(raster, false), grid(raster, true)
	field := make([dynamic]u8, 0, width * height, allocator)
	for i in 0 ..< width * height {
		x, y := i % width, i / width
		d :=
			support.min_num(distance(outer, width, x, y), 1e10) -
			support.min_num(distance(inner[:], width, x, y), 1e10)
		level := support.clamp_nan(math.round(255.0 - 255.0 * (d / radius + cutoff)), 0.0, 255.0)
		append(&field, support.saturating_cast(u8, level))
	}
	return field[:]
}

@(test)
text__tiny_sdf__tests__matches_the_distance_field_by_definition :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The scratch buffers of `transform_raster_to_sdf`.
	defer support.run_thread_destructors()
	// A fixed pseudo-random sequence: mostly empty and solid pixels,
	// some partly covered.
	state: u32 = 0x2545_f491
	next :: proc(state: ^u32) -> u32 {
		state^ ~= state^ << 13
		state^ ~= state^ >> 17
		state^ ~= state^ << 5
		return state^
	}
	for size in ([][2]u32{{1, 7}, {7, 1}, {5, 5}, {12, 9}, {30, 30}}) {
		width, height := size[0], size[1]
		for _ in 0 ..< 20 {
			raster := mln_style.bitmap_image_make(mln_style.Exclusive, {width, height})
			defer mln_style.bitmap_image_destroy(&raster)
			for &pixel in raster.data {
				switch next(&state) % 8 {
				case 0 ..= 3:
					pixel = 0
				case 4, 5:
					pixel = 255
				case:
					pixel = u8(next(&state) % 256)
				}
			}
			for radius in ([]f64{8.0, 16.0}) {
				sdf := transform_raster_to_sdf(&raster, radius, 0.25)
				defer mln_style.bitmap_image_destroy(&sdf)
				expected := brute_force(&raster, radius, 0.25)
				defer delete(expected, context.allocator)
				testing.expectf(t, slice.equal(sdf.data[:], expected), "%dx%d: %v", width, height, raster.data)
			}
		}
	}
}

// Halfway cases go away from zero, and what isn't from 0 to 255 is its nearer
// end. An infinite radius leaves the cutoff alone.
@(test)
port__text__tiny_sdf__levels_round_and_clamp :: proc(t: ^testing.T) {
	testkit.begin(t)
	defer support.run_thread_destructors()
	img := mln_style.bitmap_image_make(mln_style.Exclusive, {2, 1})
	defer mln_style.bitmap_image_destroy(&img)
	img.data[0] = 255
	Case :: struct {
		radius: f64,
		cutoff: f64,
		levels: [2]u8,
	}
	cases := [?]Case {
		// 255 - 255 * 0.5 is 127.5.
		{math.INF_F64, 0.5, {128, 128}},
		{math.INF_F64, 0.75, {64, 64}},
		{math.INF_F64, 0.0, {255, 255}},
		{math.INF_F64, -1.0, {255, 255}},
		{math.INF_F64, 1.0, {0, 0}},
		{math.INF_F64, 2.0, {0, 0}},
		// The pixels are 1 inside and 1 outside.
		{4.0, 0.5, {191, 64}},
		// Not a number.
		{math.nan_f64(), 0.5, {0, 0}},
	}
	for case_ in cases {
		sdf := transform_raster_to_sdf(&img, case_.radius, case_.cutoff)
		defer mln_style.bitmap_image_destroy(&sdf)
		testing.expect_value(t, sdf.size, img.size)
		testing.expectf(t, sdf.data[0] == case_.levels[0] && sdf.data[1] == case_.levels[1], "%v: %v", case_, sdf.data)
	}
}

// A raster without an area comes back as it is.
@(test)
port__text__tiny_sdf__an_empty_raster_stays_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	scratch := sdf_scratch_default()
	defer sdf_scratch_destroy(&scratch)
	img := mln_style.bitmap_image_make(mln_style.Exclusive, {0, 4})
	defer mln_style.bitmap_image_destroy(&img)
	sdf := transform_raster_to_sdf_with(&img, 8.0, 0.25, &scratch)
	defer mln_style.bitmap_image_destroy(&sdf)
	testing.expect_value(t, sdf.size, img.size)
	testing.expect_value(t, len(sdf.data), 0)
}
