#+test
#+private file
package mln_third_party_kurbo

import "core:testing"

import "mln:support/testkit"

expect_near :: proc(t: ^testing.T, got, want: Point, loc := #caller_location) {
	d := got - want
	testing.expect(t, d.x * d.x + d.y * d.y < 1e-18, "the points are not near each other", loc = loc)
}

@(test)
port__affine__tests__affine_basic :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := Point{3, 4}
	expect_near(t, affine_apply(AFFINE_IDENTITY, p), p)
	expect_near(t, affine_apply(affine_scale_non_uniform(2, 2), p), {6, 8})
	expect_near(t, affine_apply(affine_scale_non_uniform(2, -3), p), {6, -12})
	expect_near(t, affine_apply(affine_translate({5, 6}), p), {8, 10})
	// The transform of a skew by 2 and 4.
	expect_near(t, affine_apply({1, 4, 2, 1, 0, 0}, p), {11, 16})
}

@(test)
port__affine__tests__affine_mul :: proc(t: ^testing.T) {
	testkit.begin(t)
	a1 := Affine{1.0, 2.0, 3.0, 4.0, 5.0, 6.0}
	a2 := Affine{0.1, 1.2, 2.3, 3.4, 4.5, 5.6}
	for p in ([]Point{{1, 0}, {0, 1}, {1, 1}}) {
		expect_near(t, affine_apply(a1, affine_apply(a2, p)), affine_apply(affine_mul(a1, a2), p))
	}
}

@(test)
port__affine__applies_to_each_point_of_an_element :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := Affine{2, 0, 0, 3, 1, -1}
	testing.expect_value(t, affine_apply_el(a, Move_To{{1, 1}}), Move_To{{3, 2}})
	testing.expect_value(t, affine_apply_el(a, Line_To{{1, 1}}), Line_To{{3, 2}})
	testing.expect_value(t, affine_apply_el(a, Quad_To{{1, 1}, {2, 2}}), Quad_To{{3, 2}, {5, 5}})
	testing.expect_value(t, affine_apply_el(a, Curve_To{{1, 1}, {2, 2}, {3, 3}}), Curve_To{{3, 2}, {5, 5}, {7, 8}})
	testing.expect_value(t, affine_apply_el(a, Close_Path{}), Close_Path{})
}
