package mln_tools_render_test

// The `showPadding` overlay: lines along the edges of the viewport's padding and
// a crosshair at the middle of the visible area it leaves, drawn over a render
// as GL JS draws them, with scissored clears in its canvas's pixels.

import "core:math"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"

@(private)
TOP :: [4]u8{255, 0, 0, 255}
@(private)
BOTTOM :: [4]u8{0, 255, 0, 255}
@(private)
LEFT :: [4]u8{0, 0, 255, 255}
@(private)
RIGHT :: [4]u8{255, 0, 255, 255}
@(private)
CENTER :: [4]u8{0, 255, 255, 255}

// How wide the padding's lines are, in logical pixels.
@(private = "file")
LINE_WIDTH :: f64(3.0)
// How long and wide the crosshair's arms are, in logical pixels.
@(private = "file")
CROSSHAIR_SIZE :: f64(20.0)
@(private = "file")
CROSSHAIR_WIDTH :: f64(2.0)

// Draws the overlay of `padding`, in logical pixels from each edge of the view,
// over `image`, a render of a view `pixel_ratio` physical pixels to the logical
// one.
@(private)
draw :: proc(image: ^mln_style.Premultiplied_Image, pixel_ratio: f64, padding: mln_engine.Edge_Insets) {
	// In GL's coordinates, up from the bottom-left corner, as GL JS draws.
	width, height := f64(image.size.width) / pixel_ratio, f64(image.size.height) / pixel_ratio
	half := LINE_WIDTH / 2.0
	fill(image, pixel_ratio, {0.0, height - padding.top + half, width, LINE_WIDTH}, TOP)
	fill(image, pixel_ratio, {0.0, padding.bottom + half, width, LINE_WIDTH}, BOTTOM)
	fill(image, pixel_ratio, {padding.left - half, 0.0, LINE_WIDTH, height}, LEFT)
	fill(image, pixel_ratio, {width - padding.right - half, 0.0, LINE_WIDTH, height}, RIGHT)
	center_x := padding.left + (width - padding.left - padding.right) / 2.0
	center_y := padding.bottom + (height - padding.top - padding.bottom) / 2.0
	arm, half_width := CROSSHAIR_SIZE / 2.0, CROSSHAIR_WIDTH / 2.0
	fill(image, pixel_ratio, {center_x - half_width, center_y - arm, CROSSHAIR_WIDTH, CROSSHAIR_SIZE}, CENTER)
	fill(image, pixel_ratio, {center_x - arm, center_y - half_width, CROSSHAIR_SIZE, CROSSHAIR_WIDTH}, CENTER)
}

// Fills the part of `image` within `rect`, `{x, y, width, height}` in logical
// pixels up from the bottom-left corner, with `color`, as a scissored clear
// does: each of the rectangle's numbers in physical pixels, truncated toward
// zero, as WebGL takes them.
@(private)
fill :: proc(image: ^mln_style.Premultiplied_Image, pixel_ratio: f64, rect: [4]f64, color: [4]u8) {
	physical: [4]i64
	for value, i in rect {
		physical[i] = support.saturating_cast(i64, math.trunc(value * pixel_ratio))
	}
	x, y, w, h := physical[0], physical[1], physical[2], physical[3]
	image_width, image_height := i64(image.size.width), i64(image.size.height)
	left, right := max(x, 0), min(x + w, image_width)
	// Rows run down from the top.
	top, bottom := max(image_height - y - h, 0), min(image_height - y, image_height)
	for row in top ..< bottom {
		for column in left ..< right {
			at := int((row * image_width + column) * 4)
			for channel, i in color {
				image.data[at + i] = channel
			}
		}
	}
}
