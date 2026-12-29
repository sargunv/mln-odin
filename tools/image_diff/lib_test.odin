#+test
#+private file
package mln_tools_image_diff

import "core:testing"
import "mln:support/testkit"

SIDE :: u32(4)

filled :: proc(pixel: [4]u8) -> []u8 {
	pixel := pixel
	data := make([]u8, SIDE * SIDE * 4)
	for i in 0 ..< int(SIDE * SIDE) {
		copy(data[i * 4:], pixel[:])
	}
	return data
}

@(test)
tests__equal_images_differ_nowhere :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := make([]u8, SIDE * SIDE * 4)
	defer delete(image)
	for &byte, i in image {
		byte = u8(u32(i) * 37 % 251)
	}
	count, err := differing_pixels(image, image, SIDE, SIDE, 0.0)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, count, 0)
}

@(test)
tests__a_pixel_of_another_color_differs_and_is_drawn_red :: proc(t: ^testing.T) {
	testkit.begin(t)
	white := filled({255, 255, 255, 255})
	defer delete(white)
	other := make([]u8, len(white))
	defer delete(other)
	copy(other, white)
	at := (2 * int(SIDE) + 1) * 4
	for &byte in other[at:at + 3] {
		byte = 0
	}
	diff := make([]u8, len(white))
	defer delete(diff)
	count, err := differing_pixels(white, other, SIDE, SIDE, 0.1285, diff)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, count, 1)
	testing.expect_value(t, [4]u8{diff[at], diff[at + 1], diff[at + 2], diff[at + 3]}, [4]u8{255, 0, 0, 255})
}

@(test)
tests__a_difference_within_the_threshold_is_none :: proc(t: ^testing.T) {
	testkit.begin(t)
	gray := filled({128, 128, 128, 255})
	defer delete(gray)
	lighter := filled({132, 132, 132, 255})
	defer delete(lighter)
	within, err := differing_pixels(gray, lighter, SIDE, SIDE, 0.1285)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, within, 0)
	strict, strict_err := differing_pixels(gray, lighter, SIDE, SIDE, 0.0)
	testing.expect_value(t, strict_err, nil)
	testing.expect_value(t, strict, u64(SIDE) * u64(SIDE))
}

@(test)
tests__a_semi_transparent_pixel_compares_as_composited_over_white :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Half-transparent red, premultiplied, over white is (255, 127, 127).
	red := filled({128, 0, 0, 128})
	defer delete(red)
	composited := filled({255, 127, 127, 255})
	defer delete(composited)
	brighter := filled({255, 128, 128, 255})
	defer delete(brighter)
	same, err := differing_pixels(red, composited, SIDE, SIDE, 0.0)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, same, 0)
	other, other_err := differing_pixels(red, brighter, SIDE, SIDE, 0.0)
	testing.expect_value(t, other_err, nil)
	testing.expect_value(t, other, u64(SIDE * SIDE))
	// Half-transparent white, premultiplied, over white is white.
	half_white := filled({128, 128, 128, 128})
	defer delete(half_white)
	white := filled({255, 255, 255, 255})
	defer delete(white)
	whites, white_err := differing_pixels(half_white, white, SIDE, SIDE, 0.0)
	testing.expect_value(t, white_err, nil)
	testing.expect_value(t, whites, 0)
}

@(test)
tests__a_transparent_pixel_matches_a_white_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	transparent := filled({0, 0, 0, 0})
	defer delete(transparent)
	white := filled({255, 255, 255, 255})
	defer delete(white)
	count, err := differing_pixels(transparent, white, SIDE, SIDE, 0.0)
	testing.expect_value(t, err, nil)
	testing.expect_value(t, count, 0)
}
