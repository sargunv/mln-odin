#+test
#+private file
package mln_engine

import "core:testing"
import "mln:support/testkit"
import glam "mln:third_party/glam"

// A pose's angles come back as they were set; looking straight down, the
// roll turns into bearing.
@(test)
camera__camera_pose__camera_pose_test__orientation_angles_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		roll, pitch, bearing: f64,
		expected:             [3]f64,
	}
	cases := [?]Case {
		{0.0, 0.34, 0.22, {0.0, 0.34, 0.22}},
		{0.45, 0.34, 0.22, {0.45, 0.34, 0.22}},
		{0.45, 0.0, 0.22, {0.0, 0.0, f64(0.22) + f64(0.45)}},
	}
	for c in cases {
		pose := camera_pose_from_angles({}, c.roll, c.pitch, c.bearing)
		roll, pitch, bearing := camera_pose_orientation_angles(&pose)
		testkit.expect_abs_diff_eq(t, c.expected[0], roll, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, c.expected[1], pitch, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, c.expected[2], bearing, epsilon = 1e-9)
	}
}

// The orientation of a camera looking along a direction with an up
// direction above it: its right, up and forward directions, with the up
// direction straightened to meet the forward one; none when the two are
// parallel or up has no direction.
@(test)
camera__camera_pose__camera_pose_test__an_orientation_follows_its_forward_and_up_directions :: proc(t: ^testing.T) {
	testkit.begin(t)
	X, Y, Z :: [3]f64{1, 0, 0}, [3]f64{0, 1, 0}, [3]f64{0, 0, 1}
	NEG_X, NEG_Y, NEG_Z :: [3]f64{-1, 0, 0}, [3]f64{0, -1, 0}, [3]f64{0, 0, -1}
	Case :: struct {
		forward, up: [3]f64,
		expected:    Maybe([3][3]f64),
	}
	c_ := f64(0.707_106_781_186_547_524_400_844_362_104_849_039) // 1/√2, nearest.
	cases := [?]Case {
		// Pitched 45 degrees toward the north.
		{{0.0, -c_, -c_}, Z, [3][3]f64{X, {0.0, -c_, c_}, {0.0, -c_, -c_}}},
		// Level, looking east.
		{X, Z, [3][3]f64{Y, Z, X}},
		// Straight down, north up, then turned 45 degrees.
		{NEG_Z, NEG_Y, [3][3]f64{X, NEG_Y, NEG_Z}},
		{NEG_Z, {-c_, -c_, 0.0}, [3][3]f64{{c_, -c_, 0.0}, {-c_, -c_, 0.0}, NEG_Z}},
		// Level, looking south, with up almost along it.
		{Y, glam.d_vec3_normalize({0.0, 1.0, 1e-5}), [3][3]f64{NEG_X, Z, Y}},
		{NEG_Z, NEG_Z, nil},
		{NEG_Z, {}, nil},
	}
	for case_ in cases {
		orientation, ok := camera_pose_orientation_from_frame(case_.forward, case_.up)
		expected, expected_some := case_.expected.?
		if ok && expected_some {
			actual := [3][3]f64 {
				glam.d_quat_mul_vec3(orientation, X),
				glam.d_quat_mul_vec3(orientation, NEG_Y),
				glam.d_quat_mul_vec3(orientation, NEG_Z),
			}
			testkit.expect_abs_diff_eq(t, expected[0], actual[0], epsilon = 1e-7)
			testkit.expect_abs_diff_eq(t, expected[1], actual[1], epsilon = 1e-7)
			testkit.expect_abs_diff_eq(t, expected[2], actual[2], epsilon = 1e-7)
		} else {
			testing.expectf(t, expected_some == ok, "%v %v", case_.forward, case_.up)
		}
	}
}
