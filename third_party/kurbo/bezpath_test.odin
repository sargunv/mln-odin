#+test
#+private file
package mln_third_party_kurbo

import "core:math"
import "core:testing"

import "mln:support/testkit"

@(test)
port__bezpath__tests__test_control_box :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The box of the control points is much larger than that of the curve.
	path := bez_path_make()
	defer bez_path_destroy(&path)
	testing.expect_value(t, bez_path_control_box(&path), Rect{})
	bez_path_move_to(&path, {200, 300})
	testing.expect_value(t, bez_path_control_box(&path), Rect{200, 300, 200, 300})
	bez_path_curve_to(&path, {50, 50}, {350, 50}, {200, 300})
	testing.expect_value(t, bez_path_control_box(&path), Rect{50, 50, 350, 300})
	bez_path_quad_to(&path, {10, 400}, {20, 20})
	bez_path_line_to(&path, {360, 0})
	bez_path_close_path(&path)
	testing.expect_value(t, bez_path_control_box(&path), Rect{10, 0, 360, 400})
}

@(test)
port__bezpath__a_path_without_segments_is_empty :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := bez_path_make()
	defer bez_path_destroy(&path)
	testing.expect(t, bez_path_is_empty(&path))
	bez_path_move_to(&path, {1, 2})
	bez_path_close_path(&path)
	bez_path_move_to(&path, {3, 4})
	testing.expect(t, bez_path_is_empty(&path))
	bez_path_line_to(&path, {3, 4})
	testing.expect(t, !bez_path_is_empty(&path))
	bez_path_clear(&path)
	testing.expect(t, bez_path_is_empty(&path))
}

@(test)
port__bezpath__is_finite_checks_every_coordinate :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := bez_path_make()
	defer bez_path_destroy(&path)
	testing.expect(t, bez_path_is_finite(&path))
	for i in 0 ..< 14 {
		v: [14]f64
		for bad in ([]f64{0, math.INF_F64, math.NEG_INF_F64, math.nan_f64()}) {
			v[i] = bad
			bez_path_clear(&path)
			bez_path_move_to(&path, {v[0], v[1]})
			bez_path_line_to(&path, {v[2], v[3]})
			bez_path_quad_to(&path, {v[4], v[5]}, {v[6], v[7]})
			bez_path_curve_to(&path, {v[8], v[9]}, {v[10], v[11]}, {v[12], v[13]})
			bez_path_close_path(&path)
			testing.expect_value(t, bez_path_is_finite(&path), bad == 0)
		}
	}
}
