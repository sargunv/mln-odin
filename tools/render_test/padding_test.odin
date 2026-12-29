#+test
#+private file
package mln_tools_render_test

import "core:testing"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support/testkit"

pixel :: proc(image: ^mln_style.Premultiplied_Image, x, y: u32) -> [4]u8 {
	at := int((y * image.size.width + x) * 4)
	return {image.data[at], image.data[at + 1], image.data[at + 2], image.data[at + 3]}
}

@(test)
padding__tests__the_lines_mark_the_padding_and_the_crosshair_the_visible_areas_middle :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {100, 80})
	defer mln_style.bitmap_image_destroy(&image)
	draw(&image, 1.0, mln_engine.Edge_Insets{top = 10.0, left = 20.0, bottom = 30.0, right = 40.0})
	// The top line covers rows 80 - 10 + 1.5 = 71.5 to 74.5 up from the
	// bottom, truncated to 71 up to 74: rows 6 to 8 down from the top.
	testing.expect_value(t, pixel(&image, 50, 6), TOP)
	testing.expect_value(t, pixel(&image, 50, 8), TOP)
	testing.expect_value(t, pixel(&image, 50, 9), [4]u8{})
	// The bottom line: 31 up to 34 from the bottom, rows 46 to 48.
	testing.expect_value(t, pixel(&image, 50, 48), BOTTOM)
	// The left line: 18.5 truncated to 18, 3 wide.
	testing.expect_value(t, pixel(&image, 18, 0), LEFT)
	testing.expect_value(t, pixel(&image, 20, 0), LEFT)
	testing.expect_value(t, pixel(&image, 21, 0), [4]u8{})
	// The right line: 100 - 40 - 1.5 = 58.5, truncated to 58.
	testing.expect_value(t, pixel(&image, 58, 79), RIGHT)
	// The middle of the visible area: x 40, y 30 + 20 = 50 up, 30 down.
	testing.expect_value(t, pixel(&image, 40, 30), CENTER)
	testing.expect_value(t, pixel(&image, 30, 30), CENTER)
	testing.expect_value(t, pixel(&image, 40, 21), CENTER)
}

@(test)
padding__tests__a_rectangle_off_the_image_is_cut_to_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	image := mln_style.bitmap_image_make(mln_style.Premultiplied, {4, 4})
	defer mln_style.bitmap_image_destroy(&image)
	fill(&image, 2.0, {-1.0, -1.0, 2.0, 2.0}, TOP)
	testing.expect_value(t, pixel(&image, 0, 3), TOP)
	testing.expect_value(t, pixel(&image, 1, 3), TOP)
	testing.expect_value(t, pixel(&image, 2, 3), [4]u8{})
	testing.expect_value(t, pixel(&image, 0, 1), [4]u8{})
}
