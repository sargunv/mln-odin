#+test
#+private file
package mln_support_testkit

// The shapes that approx.odin compares, its default tolerances, and what a
// failed expectation logs.

import "core:log"
import "core:math"
import "core:testing"

// An omitted tolerance is the compared type's: f32's epsilon is far wider
// than f64's.
@(test)
port__testkit__approx_defaults_follow_the_scalar_type :: proc(t: ^testing.T) {
	begin(t)
	testing.expect_value(t, default_epsilon(f32), f32(math.F32_EPSILON))
	testing.expect_value(t, default_epsilon(f64), f64(math.F64_EPSILON))
	testing.expect_value(t, default_epsilon(i32), 0)
	testing.expect_value(t, default_max_relative(f64), f64(math.F64_EPSILON))
	testing.expect_value(t, DEFAULT_MAX_ULPS, 4)

	testing.expect(t, abs_diff_eq(f32(1), f32(1) + 1e-7))
	testing.expect(t, !abs_diff_eq(f64(1), f64(1) + 1e-7))
	testing.expect(t, abs_diff_eq(f64(1), f64(1) + 1e-7, epsilon = 1e-6))
	testing.expect(t, relative_eq(100.0, 100.0 + 1e-14))
	testing.expect(t, !relative_eq(100.0, 100.0 + 1e-12))
	testing.expect(t, relative_eq(100.0, 100.0 + 1e-12, max_relative = 1e-13))
	testing.expect(t, ulps_eq(0.1 + 0.2, 0.3))
	testing.expect(t, !ulps_eq(1.0, 1.0 + 8 * math.F64_EPSILON, epsilon = 0))
	testing.expect(t, ulps_eq(1.0, 1.0 + 8 * math.F64_EPSILON, epsilon = 0, max_ulps = 8))
}

// Integers compare by absolute difference only, with a default epsilon of 0;
// unsigned ones don't wrap.
@(test)
port__testkit__approx_integers_compare_by_absolute_difference :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, abs_diff_eq(3, 3))
	testing.expect(t, !abs_diff_eq(3, 4))
	testing.expect(t, abs_diff_eq(u8(3), u8(250), epsilon = 247))
	testing.expect(t, !abs_diff_eq(u8(250), u8(3), epsilon = 246))
	testing.expect(t, abs_diff_eq(i32(-2), i32(2), epsilon = 4))
}

// Arrays, slices, slices of arrays and matrices compare element by element;
// slices of different lengths are never equal.
@(test)
port__testkit__approx_compares_collections_element_by_element :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, abs_diff_eq([3]f64{1, 2, 3}, [3]f64{1, 2, 3 + 1e-7}, epsilon = 1e-6))
	testing.expect(t, !abs_diff_eq([3]f64{1, 2, 3}, [3]f64{1, 2.1, 3}, epsilon = 1e-6))
	testing.expect(t, relative_eq([2]f32{1, 1e6}, [2]f32{1, 1e6 + 0.0625}))
	testing.expect(t, ulps_eq([2]f64{0.1 + 0.2, 1}, [2]f64{0.3, 1}))

	a := []f32{0.5, 0.25}
	testing.expect(t, abs_diff_eq(a, []f32{0.5, 0.25}))
	testing.expect(t, !abs_diff_eq(a, []f32{0.5}))
	testing.expect(t, !relative_eq(a, []f32{0.5, 0.25, 0}))
	testing.expect(t, !ulps_eq(a[:1], a))
	testing.expect(t, abs_diff_eq([]f64{}, []f64{}))

	corners := [][2]f64{{0, 1}, {1, 0}}
	testing.expect(t, abs_diff_eq(corners, [][2]f64{{0, 1}, {1, 1e-10}}, epsilon = 1e-9))
	testing.expect(t, !abs_diff_eq(corners, [][2]f64{{0, 1}, {1, 1e-8}}, epsilon = 1e-9))
	testing.expect(t, !relative_eq(corners, corners[:1]))
	testing.expect(t, ulps_eq(corners, corners))

	m := matrix[2, 3]f64{
		1, 2, 3,
		4, 5, 6,
	}
	n := m
	n[1, 2] += 1e-12
	testing.expect(t, abs_diff_eq(m, n, epsilon = 1e-9))
	testing.expect(t, !abs_diff_eq(m, n))
	testing.expect(t, relative_eq(m, n, max_relative = 1e-12))
	testing.expect(t, !ulps_eq(m, n))

	q := quaternion(w = 1, x = 0, y = 0, z = 0)
	r := quaternion(w = 1, x = 0, y = 1e-12, z = 0)
	testing.expect(t, abs_diff_eq(q, r, epsilon = 1e-9))
	testing.expect(t, !relative_eq(q, r))
	testing.expect(t, ulps_eq(q, q))
}

// Distinct types (colours, zooms) compare as their underlying type.
@(test)
port__testkit__approx_accepts_distinct_types :: proc(t: ^testing.T) {
	begin(t)
	Color :: distinct [4]f32
	Zoom :: distinct f64
	Ring :: distinct []f64
	testing.expect(t, abs_diff_eq(Color{1, 0.5, 0, 1}, Color{1, 0.5, 1e-8, 1}))
	testing.expect(t, relative_eq(Zoom(3), Zoom(3) + 4e-16))
	testing.expect(t, !ulps_eq(Zoom(3), Zoom(3.1)))
	ring := Ring{1, 2}
	testing.expect(t, abs_diff_eq(ring, ring))
}

// A passing `expect_*` returns true and leaves the test passing.
@(test)
port__testkit__approx_expectations_pass_on_close_values :: proc(t: ^testing.T) {
	begin(t)
	testing.expect(t, expect_abs_diff_eq(t, 0.5, 0.5 + 1e-7, epsilon = 1e-6))
	testing.expect(t, expect_abs_diff_eq(t, [2]f32{1, 2}, [2]f32{1, 2}))
	testing.expect(t, expect_abs_diff_eq(t, []f64{1, 2}, []f64{1, 2}))
	testing.expect(t, expect_abs_diff_eq(t, 7, 7))
	testing.expect(t, expect_relative_eq(t, f32(1e6), f32(1e6) + 0.0625))
	testing.expect(t, expect_relative_eq(t, 2.0, 2.0002, max_relative = 1e-3))
	testing.expect(t, expect_relative_eq(t, [][2]f64{{1, 2}}, [][2]f64{{1, 2}}))
	testing.expect(t, expect_ulps_eq(t, 0.1 + 0.2, 0.3))
	testing.expect(t, expect_ulps_eq(t, matrix[2, 2]f32{
			1, 0,
			0, 1,
		}, matrix[2, 2]f32{
			1, 0,
			0, 1,
		}))
	testing.expect(t, !testing.failed(t))
}

// Every shape of every assertion, on equal values.
@(test)
port__testkit__approx_expectations_accept_every_shape :: proc(t: ^testing.T) {
	begin(t)
	v := [3]f64{1, 2, 3}
	s := []f32{1, 2}
	vs := [][2]f32{{1, 2}}
	m := matrix[2, 2]f64{
		1, 2,
		3, 4,
	}
	q := quaternion(w = 1, x = 2, y = 3, z = 4)
	testing.expect(t, expect_abs_diff_eq(t, 1.0, 1.0))
	testing.expect(t, expect_abs_diff_eq(t, v, v))
	testing.expect(t, expect_abs_diff_eq(t, s, s))
	testing.expect(t, expect_abs_diff_eq(t, vs, vs))
	testing.expect(t, expect_abs_diff_eq(t, m, m))
	testing.expect(t, expect_abs_diff_eq(t, q, q))
	testing.expect(t, expect_relative_eq(t, 1.0, 1.0))
	testing.expect(t, expect_relative_eq(t, v, v))
	testing.expect(t, expect_relative_eq(t, s, s))
	testing.expect(t, expect_relative_eq(t, vs, vs))
	testing.expect(t, expect_relative_eq(t, m, m))
	testing.expect(t, expect_relative_eq(t, q, q))
	testing.expect(t, expect_ulps_eq(t, 1.0, 1.0))
	testing.expect(t, expect_ulps_eq(t, v, v))
	testing.expect(t, expect_ulps_eq(t, s, s))
	testing.expect(t, expect_ulps_eq(t, vs, vs))
	testing.expect(t, expect_ulps_eq(t, m, m))
	testing.expect(t, expect_ulps_eq(t, q, q))
}

// A failed `expect_*` fails the test, goes on, and logs both expressions, the
// tolerances in effect and both values.
@(test)
port__testkit__approx_failures_report_expressions_tolerances_and_values :: proc(t: ^testing.T) {
	begin(t)
	run, ok := child_run(t, {"port__testkit__fixture__approx_mismatches"})
	if !ok {
		return
	}
	testing.expectf(t, run.exited && run.exit_code == 1, "the child exited with %d:\n%s", run.exit_code, run.output)
	expect_output(t, run, "assert_abs_diff_eq!(given, 0.75, epsilon = 0.001)")
	expect_output(t, run, "    left  = 0.5\n    right = 0.75")
	expect_output(
		t,
		run,
		"assert_relative_eq!(given, 0.75, epsilon = 2.220446049250313e-16, max_relative = 2.220446049250313e-16)",
	)
	expect_output(t, run, "assert_ulps_eq!([]f32{1, 2}, []f32{1, 3}, epsilon = 1.1920929e-07, max_ulps = 4)")
	expect_output(t, run, "the fixture went on after its failures")
}

@(test)
port__testkit__fixture__approx_mismatches :: proc(t: ^testing.T) {
	begin(t)
	if !in_child_run() {
		return
	}
	given := 0.5
	testing.expect(t, !expect_abs_diff_eq(t, given, 0.75, epsilon = 1e-3))
	testing.expect(t, !expect_relative_eq(t, given, 0.75))
	testing.expect(t, !expect_ulps_eq(t, []f32{1, 2}, []f32{1, 3}))
	log.info("the fixture went on after its failures")
}
