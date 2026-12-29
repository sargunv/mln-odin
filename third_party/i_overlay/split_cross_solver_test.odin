#+test
#+private file
package mln_third_party_i_overlay

import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

p :: proc(x, y: i32) -> i_float.Int_Point {
	return {x, y}
}

@(test)
port__split__cross_solver__tests__snapping_compares_squared_distance_directly_with_the_threshold :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	target := X_Segment {
		a = p(0, 0),
		b = p(5, 5),
	}
	other := X_Segment {
		a = p(0, 3),
		b = p(5, -2),
	}
	// The rounded crossing is (2, 2). Its nearest endpoint is (0, 3),
	// at squared distance 5. A threshold of 4 must not be squared again.
	crossing, crossing_ok := cross_solver_cross(&target, &other, snap_radius_make(4))
	if !testing.expect(t, crossing_ok) {
		return
	}
	testing.expect_value(t, crossing.cross_type, Cross_Type.Pure)
	testing.expect_value(t, crossing.point, p(2, 2))
	snapped, snapped_ok := cross_solver_cross(&target, &other, snap_radius_make(5))
	if !testing.expect(t, snapped_ok) {
		return
	}
	testing.expect_value(t, snapped.cross_type, Cross_Type.Other_End)
	testing.expect_value(t, snapped.point, other.a)
}

@(test)
port__split__cross_solver__tests__grid_protection_halves_between_passes :: proc(t: ^testing.T) {
	testkit.begin(t)
	a := X_Segment {
		a = p(-3, -4),
		b = p(3, 4),
	}
	b := X_Segment {
		a = p(0, 1),
		b = p(3, -5),
	}
	snap := snap_radius_make(1)
	first, first_ok := cross_solver_cross(&a, &b, snap)
	if !testing.expect(t, first_ok) {
		return
	}
	testing.expect_value(t, first.cross_type, Cross_Type.Pure)
	testing.expect_value(t, first.point, i_float.INT_POINT_ZERO)
	snap_radius_increment(&snap, 0)
	second, second_ok := cross_solver_cross(&a, &b, snap)
	if !testing.expect(t, second_ok) {
		return
	}
	testing.expect_value(t, second.cross_type, Cross_Type.Other_End)
	testing.expect_value(t, second.point, b.a)
}

@(test)
port__split__cross_solver__tests__axis_aligned_crossings_round_to_the_nearest_node :: proc(t: ^testing.T) {
	testkit.begin(t)
	horizontal := X_Segment {
		a = p(-2, -1),
		b = p(-1, -1),
	}
	vertical := X_Segment {
		a = p(-1, -2),
		b = p(-1, -1),
	}
	other0 := X_Segment {
		a = p(-2, 2),
		b = p(-1, -2),
	}
	testing.expect_value(t, cross_solver_cross_point(&horizontal, &other0), p(-1, -1))
	other1 := X_Segment {
		a = p(-2, -1),
		b = p(2, -2),
	}
	testing.expect_value(t, cross_solver_cross_point(&vertical, &other1), p(-1, -1))
}

@(test)
port__split__cross_solver__tests__boundary_crossings_match_exact_rational_coordinates :: proc(t: ^testing.T) {
	testkit.begin(t)
	signum :: proc(v: i128) -> i128 {
		return -1 if v < 0 else 1 if v > 0 else 0
	}
	hi := (i64(1) << (i_float.I32_BITS - 2)) - 1
	lo := -hi - 1
	ys := [8]i64{lo, lo + 1, lo + 2, -1, 0, 1, hi - 1, hi}
	point :: proc(x, y: i64) -> i_float.Int_Point {
		return i_float.Int_Point{i32(x), i32(y)}
	}
	for a0 in ys {
		for a1 in ys {
			for b0 in ys {
				for b1 in ys {
					// Strictly intersecting segments with the same x interval.
					// Their intersection parameter is t = n / d. Unlike the
					// general determinant formula, this oracle fits in i128
					// even for i64 coordinates and needs no UIntProduct.
					n := i128(b0) - i128(a0)
					d := (i128(a1) - i128(a0)) - (i128(b1) - i128(b0))
					if n == 0 || d == 0 || signum(n) != signum(d) || abs(n) >= abs(d) {
						continue
					}
					round :: proc(delta, n, d: i128) -> i128 {
						product := delta * abs(n)
						q := (abs(product) + abs(d) / 2) / abs(d)
						return q * (-1 if product < 0 else 1 if product > 0 else 0)
					}
					expected_x := i128(lo) + round(i128(hi) - i128(lo), n, d)
					expected_y := i128(a0) + round(i128(a1) - i128(a0), n, d)
					a := X_Segment {
						a = point(lo, a0),
						b = point(hi, a1),
					}
					b := X_Segment {
						a = point(lo, b0),
						b = point(hi, b1),
					}
					result := cross_solver_cross_point(&a, &b)
					if a0 == a1 {
						expected_x = i128(lo) + ((i128(hi) - i128(lo)) * abs(n) + (abs(d) - 1) / 2) / abs(d)
					}
					if !testing.expectf(
						t,
						[2]i64{i64(result.x), i64(result.y)} == [2]i64{i64(expected_x), i64(expected_y)},
						"i32: %v, %v, %v, %v: got %v, expected %v",
						a0,
						a1,
						b0,
						b1,
						[2]i64{i64(result.x), i64(result.y)},
						[2]i64{i64(expected_x), i64(expected_y)},
					) {
						return
					}
				}
			}
		}
	}
}

@(test)
port__split__cross_solver__tests__test_simple_cross :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1024

	ea := X_Segment {
		a = p(-s, 0),
		b = p(s, 0),
	}
	eb := X_Segment {
		a = p(0, -s),
		b = p(0, s),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Pure:
		testing.expect_value(t, i_float.INT_POINT_ZERO, result.point)
	case .Target_End, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_big_cross_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1_024_000_000

	ea := X_Segment {
		a = p(-s, 0),
		b = p(s, 0),
	}
	eb := X_Segment {
		a = p(0, -s),
		b = p(0, s),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Pure:
		testing.expect_value(t, i_float.INT_POINT_ZERO, result.point)
	case .Target_End, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_big_cross_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1_024_000_000

	ea := X_Segment {
		a = p(-s, 0),
		b = p(s, 0),
	}
	eb := X_Segment {
		a = p(1024, -s),
		b = p(1024, s),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Pure:
		testing.expect_value(t, p(1024, 0), result.point)
	case .Target_End, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_big_cross_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1_024_000_000
	q: i32 = s / 2

	ea := X_Segment {
		a = p(-s, -s),
		b = p(s, s),
	}
	eb := X_Segment {
		a = p(q, -s),
		b = p(q, s),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Pure:
		testing.expect_value(t, p(512_000_000, 512_000_000), result.point)
	case .Target_End, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_left_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1_024_000_000

	ea := X_Segment {
		a = p(-s, 0),
		b = p(s, 0),
	}
	eb := X_Segment {
		a = p(-s, -s),
		b = p(-s, s),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Target_End:
		testing.expect_value(t, p(-s, 0), result.point)
	case .Pure, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_right_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1_024_000_000

	ea := X_Segment {
		a = p(-s, 0),
		b = p(s, 0),
	}
	eb := X_Segment {
		a = p(s, -s),
		b = p(s, s),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Target_End:
		testing.expect_value(t, p(s, 0), result.point)
	case .Pure, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_left_top :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1_024_000_000

	ea := X_Segment {
		a = p(-s, s),
		b = p(s, s),
	}
	eb := X_Segment {
		a = p(-s, s),
		b = p(-s, -s),
	}

	result := testkit.maybe(cross_solver_cross(&ea, &eb, snap_radius_make(2)))
	_, is_some := result.?
	testing.expect(t, !is_some)
}

@(test)
port__split__cross_solver__tests__test_real_case_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	ea := X_Segment {
		a = p(7256, -14637),
		b = p(7454, -15045),
	}
	eb := X_Segment {
		a = p(7343, -14833),
		b = p(7506, -15144),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Pure:
	case .Target_End, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_real_case_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	ea := X_Segment {
		a = p(-8555798, -1599355),
		b = p(-1024000, 0),
	}
	eb := X_Segment {
		a = p(-8571363, 1513719),
		b = p(-1023948, -10239),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Pure:
		testing.expect_value(t, p(-1048691, -5243), result.point)
	case .Target_End, .Other_End, .Overlay:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_real_case_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	ea := X_Segment {
		a = p(-8555798, -1599355),
		b = p(513224, -5243),
	}
	eb := X_Segment {
		a = p(-8555798, -1599355),
		b = p(513224, -5243),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Overlay:
		testing.expect_value(t, i_float.INT_POINT_ZERO, result.point)
	case .Pure, .Target_End, .Other_End:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_real_case_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	ea := X_Segment {
		a = p(-276659431, 380789039),
		b = p(-221915258, 435533212),
	}
	eb := X_Segment {
		a = p(-276659432, 380789038),
		b = p(-276659430, 380789040),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Overlay:
		testing.expect_value(t, i_float.INT_POINT_ZERO, result.point)
	case .Pure, .Target_End, .Other_End:
		testing.fail_now(t, "Fail cross result")
	}
}

@(test)
port__split__cross_solver__tests__test_penetration :: proc(t: ^testing.T) {
	testkit.begin(t)
	s: i32 = 1024

	ea := X_Segment {
		a = p(-s, 0),
		b = p(s / 2, 0),
	}
	eb := X_Segment {
		a = p(0, 0),
		b = p(s, 0),
	}

	result, ok := cross_solver_cross(&ea, &eb, snap_radius_make(2))
	if !testing.expect(t, ok) {
		return
	}

	switch result.cross_type {
	case .Overlay:
		testing.expect_value(t, i_float.INT_POINT_ZERO, result.point)
	case .Pure, .Target_End, .Other_End:
		testing.fail_now(t, "Fail cross result")
	}
}
