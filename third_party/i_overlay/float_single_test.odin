#+test
#+private file
package mln_third_party_i_overlay

import "core:math"
import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

expect_one_square :: proc(t: ^testing.T, shapes: i_shape.Shapes, loc := #caller_location) {
	testing.expect_value(t, len(shapes), 1, loc = loc)
	if len(shapes) != 1 {
		return
	}
	testing.expect_value(t, len(shapes[0]), 1, loc = loc)
	if len(shapes[0]) != 1 {
		return
	}
	testing.expect_value(t, len(shapes[0][0]), 4, loc = loc)
}

@(test)
port__float__single__tests__test_contour :: proc(t: ^testing.T) {
	testkit.begin(t)
	left_rect := [][2]f64{{0.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {1.0, 0.0}}
	right_rect := [][2]f64{{1.0, 0.0}, {1.0, 1.0}, {2.0, 1.0}, {2.0, 0.0}}

	shapes := single_float_overlay_overlay(left_rect, right_rect, .Union, .Even_Odd)
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

@(test)
port__float__single__tests__test_contours :: proc(t: ^testing.T) {
	testkit.begin(t)
	r3 := [][][2]f64 {
		{{0.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {1.0, 0.0}},
		{{0.0, 1.0}, {0.0, 2.0}, {1.0, 2.0}, {1.0, 1.0}},
		{{1.0, 1.0}, {1.0, 2.0}, {2.0, 2.0}, {2.0, 1.0}},
	}
	right_bottom_rect := [][2]f64{{1.0, 0.0}, {1.0, 1.0}, {2.0, 1.0}, {2.0, 0.0}}

	overlay := float_overlay_with_subj_and_clip(r3, right_bottom_rect)
	defer float_overlay_destroy(&overlay)
	shapes := float_overlay(&overlay, .Union, .Even_Odd)
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

@(test)
port__float__single__tests__test_shapes :: proc(t: ^testing.T) {
	testkit.begin(t)
	rects := [][][2]f64 {
		{{0.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {1.0, 0.0}},
		{{0.0, 1.0}, {0.0, 2.0}, {1.0, 2.0}, {1.0, 1.0}},
		{{1.0, 1.0}, {1.0, 2.0}, {2.0, 2.0}, {2.0, 1.0}},
	}
	input := make(i_shape.Shapes)
	defer i_shape.shapes_destroy(&input)
	shape := make(i_shape.Shape)
	for r in rects {
		contour := make(i_shape.Contour)
		append(&contour, ..r)
		append(&shape, contour)
	}
	append(&input, shape)
	right_bottom_rect := [][2]f64{{1.0, 0.0}, {1.0, 1.0}, {2.0, 1.0}, {2.0, 0.0}}

	overlay := float_overlay_with_subj_and_clip(input[:], right_bottom_rect)
	defer float_overlay_destroy(&overlay)
	shapes := float_overlay(&overlay, .Union, .Even_Odd)
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

// A coordinate past the limit gives no shapes, whichever operand and rule it
// is.
@(test)
port__float__single__coordinates_past_the_limit_give_no_shapes :: proc(t: ^testing.T) {
	testkit.begin(t)
	square := [][2]f64{{0.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {1.0, 0.0}}
	limit := i_float.F64_MAX_COORDINATE
	for x in ([]f64{limit * 2, -limit * 2, math.INF_F64, math.NEG_INF_F64, math.nan_f64()}) {
		for at in 0 ..< 4 {
			outside := [4][2]f64{{0.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {1.0, 0.0}}
			outside[at] = {x, 0.5}
			for operands in ([][2]Shape_Resource{{outside[:], square}, {square, outside[:]}}) {
				for rule in ([]Overlay_Rule{.Union, .Intersect, .Difference}) {
					shapes := single_float_overlay_overlay(operands[0], operands[1], rule, .Non_Zero)
					testing.expect_value(t, len(shapes), 0)
					i_shape.shapes_destroy(&shapes)
				}
			}
			outside[at] = {0.5, x}
			shapes := single_float_overlay_overlay(outside[:], square, .Union, .Non_Zero)
			testing.expect_value(t, len(shapes), 0)
			i_shape.shapes_destroy(&shapes)
		}
	}
	// The limit itself is a coordinate.
	largest := [][2]f64{{-limit, -limit}, {-limit, limit}, {limit, limit}, {limit, -limit}}
	shapes := single_float_overlay_overlay(largest, square, .Union, .Non_Zero)
	defer i_shape.shapes_destroy(&shapes)
	expect_one_square(t, shapes)
}
