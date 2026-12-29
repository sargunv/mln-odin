#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_shape "mln:third_party/i_shape"

LEFT_RECT :: [4][2]f64{{0.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {1.0, 0.0}}
RIGHT_RECT :: [4][2]f64{{1.0, 0.0}, {1.0, 1.0}, {2.0, 1.0}, {2.0, 0.0}}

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

union_of :: proc(subj, clip: Shape_Resource) -> i_shape.Shapes {
	overlay := float_overlay_with_subj_and_clip(subj, clip)
	defer float_overlay_destroy(&overlay)
	return float_overlay(&overlay, .Union, .Even_Odd)
}

@(test)
port__float__overlay__tests__test_contour_fixed :: proc(t: ^testing.T) {
	testkit.begin(t)
	left_rect, right_rect := LEFT_RECT, RIGHT_RECT

	shapes := union_of(left_rect[:], right_rect[:])
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

@(test)
port__float__overlay__tests__test_contour_vec :: proc(t: ^testing.T) {
	testkit.begin(t)
	left, right := LEFT_RECT, RIGHT_RECT
	left_rect := make([dynamic][2]f64)
	defer delete(left_rect)
	append(&left_rect, ..left[:])
	right_rect := make([dynamic][2]f64)
	defer delete(right_rect)
	append(&right_rect, ..right[:])

	shapes := union_of(left_rect[:], right_rect[:])
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

@(test)
port__float__overlay__tests__test_options_clean_result_depends_on_int_bits :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, !OVERLAY_OPTIONS_DEFAULT.clean_result)
}

@(test)
port__float__overlay__tests__test_contour_slice :: proc(t: ^testing.T) {
	testkit.begin(t)
	left_rect, right_rect := LEFT_RECT, RIGHT_RECT

	shapes := union_of(left_rect[:], right_rect[:])
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

RECTS :: [3][4][2]f64 {
	{{0.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {1.0, 0.0}},
	{{0.0, 1.0}, {0.0, 2.0}, {1.0, 2.0}, {1.0, 1.0}},
	{{1.0, 1.0}, {1.0, 2.0}, {2.0, 2.0}, {2.0, 1.0}},
}

@(test)
port__float__overlay__tests__test_contours_vec :: proc(t: ^testing.T) {
	testkit.begin(t)
	rects := RECTS
	contours := [][][2]f64{rects[0][:], rects[1][:], rects[2][:]}
	right_bottom_rect := RIGHT_RECT

	shapes := union_of(contours, right_bottom_rect[:])
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

@(test)
port__float__overlay__tests__test_contours_slice :: proc(t: ^testing.T) {
	testkit.begin(t)
	rects := RECTS
	contours := [][][2]f64{rects[0][:], rects[1][:], rects[2][:]}
	right_bottom_rect := RIGHT_RECT

	shapes := union_of(contours, right_bottom_rect[:])
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

// `rects` as one i_shape shape list.
rects_shapes :: proc() -> i_shape.Shapes {
	rects := RECTS
	shape := make(i_shape.Shape)
	for &r in rects {
		contour := make(i_shape.Contour)
		append(&contour, ..r[:])
		append(&shape, contour)
	}
	shapes := make(i_shape.Shapes)
	append(&shapes, shape)
	return shapes
}

@(test)
port__float__overlay__tests__test_shapes :: proc(t: ^testing.T) {
	testkit.begin(t)
	input := rects_shapes()
	defer i_shape.shapes_destroy(&input)
	right_bottom_rect := RIGHT_RECT

	shapes := union_of(input[:], right_bottom_rect[:])
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

@(test)
port__float__overlay__tests__test_different_resource :: proc(t: ^testing.T) {
	testkit.begin(t)
	res_0 := rects_shapes()
	defer i_shape.shapes_destroy(&res_0)
	res_1 := RIGHT_RECT

	shapes := union_of(res_0[:], res_1[:])
	defer i_shape.shapes_destroy(&shapes)

	expect_one_square(t, shapes)
}

// A list of one-contour shapes.
square_shapes :: proc(squares: [][4][2]f64) -> i_shape.Shapes {
	shapes := make(i_shape.Shapes)
	for &s in squares {
		contour := make(i_shape.Contour)
		append(&contour, ..s[:])
		shape := make(i_shape.Shape)
		append(&shape, contour)
		append(&shapes, shape)
	}
	return shapes
}

@(test)
port__float__overlay__tests__test_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	subj_squares := [][4][2]f64 {
		{{175.0, 475.0}, {175.0, 375.0}, {275.0, 375.0}, {275.0, 475.0}},
		{{175.0, 325.0}, {175.0, 225.0}, {275.0, 225.0}, {275.0, 325.0}},
		{{175.0, 175.0}, {175.0, 75.0}, {275.0, 75.0}, {275.0, 175.0}},
		{{325.0, 475.0}, {325.0, 375.0}, {425.0, 375.0}, {425.0, 475.0}},
		{{325.0, 325.0}, {325.0, 225.0}, {425.0, 225.0}, {425.0, 325.0}},
		{{325.0, 175.0}, {325.0, 75.0}, {425.0, 75.0}, {425.0, 175.0}},
		{{475.0, 475.0}, {475.0, 375.0}, {575.0, 375.0}, {575.0, 475.0}},
		{{475.0, 325.0}, {475.0, 225.0}, {575.0, 225.0}, {575.0, 325.0}},
		{{475.0, 175.0}, {475.0, 75.0}, {575.0, 75.0}, {575.0, 175.0}},
	}
	clip_squares := [][4][2]f64 {
		{{250.0, 400.0}, {250.0, 300.0}, {350.0, 300.0}, {350.0, 400.0}},
		{{250.0, 250.0}, {250.0, 150.0}, {350.0, 150.0}, {350.0, 250.0}},
		{{400.0, 400.0}, {400.0, 300.0}, {500.0, 300.0}, {500.0, 400.0}},
		{{400.0, 250.0}, {400.0, 150.0}, {500.0, 150.0}, {500.0, 250.0}},
	}
	subj := square_shapes(subj_squares)
	defer i_shape.shapes_destroy(&subj)
	clip := square_shapes(clip_squares)
	defer i_shape.shapes_destroy(&clip)

	overlay := float_overlay_with_subj_and_clip(subj[:], clip[:])
	defer float_overlay_destroy(&overlay)

	result := float_overlay(&overlay, .Intersect, .Even_Odd)
	defer i_shape.shapes_destroy(&result)

	testing.expect_value(t, len(result), 16)
}
