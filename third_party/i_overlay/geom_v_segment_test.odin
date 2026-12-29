#+test
#+private file
package mln_third_party_i_overlay

import "core:slice"
import "core:testing"

import "mln:support/testkit"
import i_float "mln:third_party/i_float"

@(test)
port__geom__v_segment__tests__test_00 :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := i_float.Int_Point{-10, 10}
	s := V_Segment {
		a = i_float.Int_Point{-10, -10},
		b = i_float.Int_Point{10, -10},
	}
	order := v_segment_is_under_point_order(s, p)
	testing.expect_value(t, order, slice.Ordering.Less)
}
