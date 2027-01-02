#+test
#+private file
package mln_engine

import "core:slice"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A part at `origin`, with the bitmap's corner there and `ratio` texels for each unit.
part :: proc(origin: [2]f32, bitmap: Glyph_Bitmap, ratio: f32) -> Glyph_Image_Part {
	return {origin = origin, ratio = ratio, bitmap = bitmap}
}

// Images in temp memory.
color_image :: proc(width, height: u32, pixels: []u8) -> Glyph_Bitmap {
	return mln_style.Premultiplied_Image {
		size = {width, height},
		data = slice.clone_to_dynamic(pixels, context.temp_allocator),
	}
}

alpha_image :: proc(width, height: u32, pixels: []u8) -> Glyph_Bitmap {
	return mln_style.Alpha_Image{size = {width, height}, data = slice.clone_to_dynamic(pixels, context.temp_allocator)}
}

@(test)
image__glyph__tests__combine_bilinear_resamples_fractional_color_offsets :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A red bar of two pixels by one, half a unit to the right.
	bar := color_image(2, 1, {255, 0, 0, 255, 255, 0, 0, 255})
	parts := []Glyph_Image_Part{part({0.5, 0.0}, bar, 1.0)}
	output, ok := glyph_image_combine(parts, 1)
	defer sprite_output_destroy(&output)
	if !testing.expect(t, ok) {
		return
	}
	// From 0.5 to 2.5 takes three pixels, of which the outer are half covered.
	testing.expect_value(t, [2]u32{output.info.width, output.info.height}, [2]u32{3, 1})
	testing.expect_value(t, output.info.sdf, false)
	expected := []u8{128, 0, 0, 128, 255, 0, 0, 255, 128, 0, 0, 128}
	testing.expectf(t, slice.equal(output.bytes[:], expected), "%v", output.bytes)
}

@(test)
image__glyph__tests__combine_sdf_takes_bilinear_max_distance_union :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two fields of 8 by 4 texels at 32 pixels per em, side by side. Each falls off
	// from a ridge 3 units in, where the distance is one unit inside.
	RATIO :: f32(4.0 / 3.0)
	texels: [8 * 4]u8
	for &texel, i in texels {
		distance := 1.0 - abs((f32(i % 8) + 0.5) / RATIO - 3.0)
		texel = to_u8(0.75 + distance / 8.0)
	}
	field := alpha_image(8, 4, texels[:])
	parts := []Glyph_Image_Part{part({0.0, 0.0}, field, RATIO), part({4.0, 0.0}, field, RATIO)}
	canvas := Glyph_Image_Canvas {
		width   = 20,
		height  = 6,
		density = 2.0,
	}
	rgba := glyph_image_combine_sdf(parts, &canvas)
	defer delete(rgba)
	// The third row, away from the zero around the top and bottom.
	row: [20]u8
	for &a, x in row {
		a = rgba[4 * (2 * 20 + x) + 3]
	}
	// The ridges are at 6 and 14 pixels, and halfway both are two units away.
	testing.expectf(t, max(row[5], row[6]) >= 210, "the first ridge: %v", row)
	testing.expectf(t, max(row[13], row[14]) >= 210, "the second ridge: %v", row)
	testing.expect_value(t, row[9], row[10])
	testing.expectf(t, row[10] >= 150 && row[10] <= 170, "the valley between them: %v", row)
}

@(test)
image__glyph__tests__combine_mixed_sdf_and_color_composites_antialiased_foreground :: proc(t: ^testing.T) {
	testkit.begin(t)
	// A field that is at its edge everywhere, so that black covers half of the green.
	green: [4 * 4]u8
	for &channel, i in green {
		channel = 255 if i % 4 == 1 || i % 4 == 3 else 0
	}
	edge := [4]u8 {
		0 ..< 4 = to_u8(0.75),
	}
	parts := []Glyph_Image_Part {
		part({0.0, 0.0}, color_image(2, 2, green[:]), 1.0),
		part({0.0, 0.0}, alpha_image(2, 2, edge[:]), 1.0),
	}
	canvas := Glyph_Image_Canvas {
		width   = 2,
		height  = 2,
		density = 1.0,
	}
	rgba := glyph_image_combine_rgba(parts, &canvas)
	defer delete(rgba)
	testing.expectf(t, rgba[0] == 0 && rgba[2] == 0 && rgba[3] == 255, "%v", rgba[:4])
	testing.expectf(t, rgba[1] >= 126 && rgba[1] <= 130, "expected half-darkened green, got %v", rgba[:4])
}
