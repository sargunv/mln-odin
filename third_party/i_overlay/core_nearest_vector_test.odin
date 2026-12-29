#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

@(test)
port__core__nearest_vector__tests__test_nearest_ccw_vector_creation :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{0, 1}

	nearest_ccw := nearest_vector_make(c, a, b, 0, false)

	testing.expect_value(t, nearest_ccw.va, i_float.Int_Vector{1, 0})
	testing.expect_value(t, nearest_ccw.vb, i_float.Int_Vector{0, 1})
	testing.expect(t, !nearest_ccw.ab_more_180)
}

@(test)
port__core__nearest_vector__tests__test_nearest_ccw_vector_add_less_than_180 :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{0, 1}

	nearest_ccw := nearest_vector_make(c, a, b, 0, false)
	p := i_float.Int_Point{-1, 0}

	nearest_vector_add(&nearest_ccw, p, 1)
	testing.expect_value(t, nearest_ccw.vb, i_float.Int_Vector{0, 1})
	testing.expect(t, !nearest_ccw.ab_more_180)
}

@(test)
port__core__nearest_vector__tests__test_nearest_ccw_vector_add_more_than_180 :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{-1, 0}

	nearest_ccw := nearest_vector_make(c, a, b, 0, false)
	p := i_float.Int_Point{0, 1}
	nearest_vector_add(&nearest_ccw, p, 1)
	testing.expect_value(t, nearest_ccw.vb, i_float.Int_Vector{0, 1})
	testing.expect(t, !nearest_ccw.ab_more_180)
}

@(test)
port__core__nearest_vector__tests__test_nearest_ccw_vector_no_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{0, 1}

	nearest_ccw := nearest_vector_make(c, a, b, 0, false)
	p := i_float.Int_Point{1, 1}

	nearest_vector_add(&nearest_ccw, p, 1)

	testing.expect_value(t, nearest_ccw.vb, i_float.Int_Vector{1, 1})
}

@(test)
port__core__nearest_vector__tests__test_ccw_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{-1, -1}
	a := i_float.Int_Point{0, -1}
	b := i_float.Int_Point{-2, -1}

	nearest_ccw := nearest_vector_make(c, a, b, 1, false)
	p := i_float.Int_Point{-1, -2}

	nearest_vector_add(&nearest_ccw, p, 3)

	testing.expect_value(t, nearest_ccw.best_id, 1)
}

@(test)
port__core__nearest_vector__tests__test_nearest_cw_vector_creation :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{0, -1}

	nearest_cw := nearest_vector_make(c, a, b, 0, true)

	testing.expect_value(t, nearest_cw.va, i_float.Int_Vector{1, 0})
	testing.expect_value(t, nearest_cw.vb, i_float.Int_Vector{0, -1})
	testing.expect(t, !nearest_cw.ab_more_180)
}

@(test)
port__core__nearest_vector__tests__test_nearest_cw_vector_add_less_than_180 :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{0, -1}

	nearest_cw := nearest_vector_make(c, a, b, 0, true)
	p := i_float.Int_Point{-1, 0}

	nearest_vector_add(&nearest_cw, p, 1)
	testing.expect_value(t, nearest_cw.vb, i_float.Int_Vector{0, -1})
	testing.expect(t, !nearest_cw.ab_more_180)
}

@(test)
port__core__nearest_vector__tests__test_nearest_cw_vector_add_more_than_180 :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{-1, 0}

	nearest_cw := nearest_vector_make(c, a, b, 0, true)
	p := i_float.Int_Point{0, -1}
	nearest_vector_add(&nearest_cw, p, 1)
	testing.expect_value(t, nearest_cw.vb, i_float.Int_Vector{0, -1})
	testing.expect(t, !nearest_cw.ab_more_180)
}

@(test)
port__core__nearest_vector__tests__test_nearest_cw_vector_no_update :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}
	b := i_float.Int_Point{0, -1}

	nearest_cw := nearest_vector_make(c, a, b, 0, true)
	p := i_float.Int_Point{1, 1}

	nearest_vector_add(&nearest_cw, p, 1)

	testing.expect_value(t, nearest_cw.vb, i_float.Int_Vector{0, -1})
}

@(test)
port__core__nearest_vector__tests__test_cw_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{-1, -1}
	a := i_float.Int_Point{0, -1}
	b := i_float.Int_Point{-2, -1}

	nearest_cw := nearest_vector_make(c, a, b, 1, true)
	p := i_float.Int_Point{-1, -2}

	nearest_vector_add(&nearest_cw, p, 3)

	testing.expect_value(t, nearest_cw.best_id, 3)
}

// A candidate along the target vector is a full turn away from it, so it never
// replaces a nearer vector.
@(test)
port__core__nearest_vector__a_vector_along_the_target_is_a_full_turn :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := i_float.Int_Point{0, 0}
	a := i_float.Int_Point{1, 0}

	nearest_cw := nearest_vector_make(c, a, i_float.Int_Point{0, -1}, 0, true)
	nearest_vector_add(&nearest_cw, i_float.Int_Point{2, 0}, 1)
	testing.expect_value(t, nearest_cw.best_id, 0)

	nearest_ccw := nearest_vector_make(c, a, i_float.Int_Point{0, 1}, 0, false)
	nearest_vector_add(&nearest_ccw, i_float.Int_Point{2, 0}, 1)
	testing.expect_value(t, nearest_ccw.best_id, 0)
}
