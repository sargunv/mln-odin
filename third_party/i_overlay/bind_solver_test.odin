#+test
#+private file
package mln_third_party_i_overlay

import "core:slice"
import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

@(test)
port__bind__solver__tests__test_sort :: proc(t: ^testing.T) {
	testkit.begin(t)
	s0 := V_Segment {
		a = i_float.Int_Point{0, -2},
		b = i_float.Int_Point{10, -2},
	}
	s1 := V_Segment {
		a = i_float.Int_Point{2, 3},
		b = i_float.Int_Point{3, 0},
	}
	by_a := i_float.int_point_cmp(s0.a, s1.a)
	long_result: slice.Ordering
	switch by_a {
	case .Equal:
		long_result = v_segment_cmp_by_angle(s0, s1)
	case .Less, .Greater:
		long_result = by_a
	}

	// By `a` against `b`, which are equal here, then by angle.
	short_result := i_float.int_point_cmp(s0.a, s1.b)
	if short_result == .Equal {
		short_result = v_segment_cmp_by_angle(s0, s1)
	}

	testing.expect_value(t, short_result, long_result)
	testing.expect_value(t, slice.Ordering.Less, long_result)
}

// The binder sizes its scan collection with `int_log2_sqrt`.
@(test)
port__util__log__tests__test_0 :: proc(t: ^testing.T) {
	testkit.begin(t)
	tests := [][2]int{{0, 1}, {1, 2}, {3, 2}, {15, 4}, {16, 8}, {255, 16}, {256, 32}}

	for test in tests {
		a := int_log2_sqrt(test[0])
		b := test[1]
		testing.expect_value(t, a, b)
	}
}
