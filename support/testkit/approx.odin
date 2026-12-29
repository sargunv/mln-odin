package mln_support_testkit

import "base:intrinsics"
import "base:runtime"
import "core:testing"

// Comparisons within a tolerance, as the approx crate 0.5.1 makes them: of
// floats, integers (absolute difference only), quaternions, and slices, arrays
// and matrices of them, scalar by scalar.
//
// A tolerance has the scalar type of the compared values. An omitted one is the
// type's: its machine epsilon for `epsilon` (0 for integers) and
// `max_relative`, and 4 for `max_ulps`.

DEFAULT_MAX_ULPS :: u32(4)

// The type's machine epsilon for floats, 0 for integers.
default_epsilon :: proc "contextless" ($T: typeid) -> T where intrinsics.type_is_numeric(T) {
	when intrinsics.type_is_float(T) {
		when size_of(T) == 4 {
			return T(F32_EPSILON)
		} else {
			return T(F64_EPSILON)
		}
	} else {
		return 0
	}
}

// The type's machine epsilon.
default_max_relative :: proc "contextless" ($T: typeid) -> T where intrinsics.type_is_float(T) {
	return default_epsilon(T)
}

@(private = "file")
F32_EPSILON :: 1.0 / (1 << 23)
@(private = "file")
F64_EPSILON :: 1.0 / (1 << 52)

// A NaN is never equal, and neither are two equal infinities: their difference
// is NaN.
@(private = "file")
scalar_abs_diff_eq :: proc "contextless" (
	a, b, epsilon: $T,
) -> bool where intrinsics.type_is_float(T) && (size_of(T) == 4 || size_of(T) == 8) ||
	intrinsics.type_is_integer(T) {
	when intrinsics.type_is_float(T) {
		return abs(a - b) <= epsilon
	} else {
		// The difference of unsigned values must not wrap.
		return (a - b if a > b else b - a) <= epsilon
	}
}

// After Bruce Dawson's "Comparing Floating Point Numbers, 2012 Edition".
@(private = "file")
scalar_relative_eq :: proc "contextless" (
	a, b, epsilon, max_relative: $T,
) -> bool where intrinsics.type_is_float(T) &&
	(size_of(T) == 4 || size_of(T) == 8) {
	// Handle same infinities.
	if a == b {
		return true
	}
	// Handle remaining infinities.
	if is_infinite(a) || is_infinite(b) {
		return false
	}
	abs_diff := abs(a - b)
	// For when the numbers are really close together.
	if abs_diff <= epsilon {
		return true
	}
	abs_a := abs(a)
	abs_b := abs(b)
	largest := abs_b if abs_b > abs_a else abs_a
	// Use a relative difference comparison.
	return abs_diff <= largest * max_relative
}

// Whether the floats are at most `max_ulps` representable values apart, or
// `epsilon`.
@(private = "file")
scalar_ulps_eq :: proc "contextless" (
	a, b, epsilon: $T,
	max_ulps: u32,
) -> bool where intrinsics.type_is_float(T) &&
	(size_of(T) == 4 || size_of(T) == 8) {
	// For when the numbers are really close together.
	if abs(a - b) <= epsilon {
		return true
	}
	// Values of different signs are never close in ULPs, and a NaN is close to
	// nothing.
	if is_nan(a) || is_nan(b) || sign_bit(a) != sign_bit(b) {
		return false
	}
	// ULPs difference comparison, on the bits as unsigned integers.
	when size_of(T) == 4 {
		x, y := transmute(u32)a, transmute(u32)b
		return (y - x if x <= y else x - y) <= max_ulps
	} else {
		x, y := transmute(u64)a, transmute(u64)b
		return (y - x if x <= y else x - y) <= u64(max_ulps)
	}
}

@(private = "file")
is_nan :: proc "contextless" (x: $T) -> bool {
	return x != x
}

@(private = "file")
is_infinite :: proc "contextless" (x: $T) -> bool {
	return !is_nan(x) && is_nan(x - x)
}

@(private = "file")
sign_bit :: proc "contextless" (x: $T) -> bool {
	when size_of(T) == 4 {
		return transmute(u32)x >> 31 != 0
	} else {
		return transmute(u64)x >> 63 != 0
	}
}

// The tolerances in effect, and the comparison they decide of every scalar of
// two values.

@(private = "file")
Abs_Diff :: struct($E: typeid) {
	epsilon: E,
}

@(private = "file")
Relative :: struct($E: typeid) {
	epsilon, max_relative: E,
}

@(private = "file")
Ulps :: struct($E: typeid) {
	epsilon:  E,
	max_ulps: u32,
}

@(private = "file")
abs_diff_tolerance :: proc "contextless" (epsilon: Maybe($E)) -> Abs_Diff(E) {
	return {epsilon.? or_else default_epsilon(E)}
}

@(private = "file")
relative_tolerance :: proc "contextless" (epsilon, max_relative: Maybe($E)) -> Relative(E) {
	return {epsilon.? or_else default_epsilon(E), max_relative.? or_else default_max_relative(E)}
}

@(private = "file")
ulps_tolerance :: proc "contextless" (epsilon: Maybe($E), max_ulps: u32) -> Ulps(E) {
	return {epsilon.? or_else default_epsilon(E), max_ulps}
}

@(private = "file")
scalar_close_abs_diff :: proc "contextless" (a, b: $E, tolerance: Abs_Diff(E)) -> bool {
	return scalar_abs_diff_eq(a, b, tolerance.epsilon)
}

@(private = "file")
scalar_close_relative :: proc "contextless" (a, b: $E, tolerance: Relative(E)) -> bool {
	return scalar_relative_eq(a, b, tolerance.epsilon, tolerance.max_relative)
}

@(private = "file")
scalar_close_ulps :: proc "contextless" (a, b: $E, tolerance: Ulps(E)) -> bool {
	return scalar_ulps_eq(a, b, tolerance.epsilon, tolerance.max_ulps)
}

@(private = "file")
scalar_close :: proc {
	scalar_close_abs_diff,
	scalar_close_relative,
	scalar_close_ulps,
}

// Whether every scalar of `a` is close to `b`'s. Slices of different lengths
// are not.
@(private = "file")
all_close :: proc "contextless" (a, b: $T, tolerance: $L) -> bool {
	when intrinsics.type_is_array(T) || intrinsics.type_is_slice(T) {
		if len(a) != len(b) {
			return false
		}
		for i in 0 ..< len(a) {
			if !all_close(a[i], b[i], tolerance) {
				return false
			}
		}
		return true
	} else when intrinsics.type_is_matrix(T) {
		return all_close(intrinsics.matrix_flatten(a), intrinsics.matrix_flatten(b), tolerance)
	} else when intrinsics.type_is_quaternion(T) {
		Components :: [4]intrinsics.type_elem_type(T)
		return all_close(transmute(Components)a, transmute(Components)b, tolerance)
	} else {
		return scalar_close(a, b, tolerance)
	}
}

// The predicates. Each has a form for matrices, whose scalar type
// `type_elem_type` does not give.

abs_diff_eq_values :: proc "contextless" (
	a, b: $T,
	epsilon: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
) -> bool where !intrinsics.type_is_matrix(T) {
	return all_close(a, b, abs_diff_tolerance(epsilon))
}

abs_diff_eq_matrix :: proc "contextless" (a, b: $M/matrix[$R, $C]$E, epsilon: Maybe(E) = nil) -> bool {
	return all_close(a, b, abs_diff_tolerance(epsilon))
}

// Whether `a` and `b` are at most `epsilon` apart.
abs_diff_eq :: proc {
	abs_diff_eq_values,
	abs_diff_eq_matrix,
}

relative_eq_values :: proc "contextless" (
	a, b: $T,
	epsilon: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
	max_relative: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
) -> bool where !intrinsics.type_is_matrix(T) {
	return all_close(a, b, relative_tolerance(epsilon, max_relative))
}

relative_eq_matrix :: proc "contextless" (
	a, b: $M/matrix[$R, $C]$E,
	epsilon: Maybe(E) = nil,
	max_relative: Maybe(E) = nil,
) -> bool {
	return all_close(a, b, relative_tolerance(epsilon, max_relative))
}

// Whether `a` and `b` are at most `epsilon` apart, or `max_relative` of the
// larger one.
relative_eq :: proc {
	relative_eq_values,
	relative_eq_matrix,
}

ulps_eq_values :: proc "contextless" (
	a, b: $T,
	epsilon: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
	max_ulps := DEFAULT_MAX_ULPS,
) -> bool where !intrinsics.type_is_matrix(T) {
	return all_close(a, b, ulps_tolerance(epsilon, max_ulps))
}

ulps_eq_matrix :: proc "contextless" (
	a, b: $M/matrix[$R, $C]$E,
	epsilon: Maybe(E) = nil,
	max_ulps := DEFAULT_MAX_ULPS,
) -> bool {
	return all_close(a, b, ulps_tolerance(epsilon, max_ulps))
}

// Whether `a` and `b` are at most `epsilon` apart, or `max_ulps` representable
// values.
ulps_eq :: proc {
	ulps_eq_values,
	ulps_eq_matrix,
}

// The expectations: `testing.expect`s that log the two expressions, the
// tolerances in effect and both values, and return whether the values were
// equal. Like every `testing.expect`, a failure fails the test and the test
// goes on.

expect_abs_diff_eq_values :: proc(
	t: ^testing.T,
	a, b: $T,
	epsilon: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
	loc := #caller_location,
	a_expr := #caller_expression(a),
	b_expr := #caller_expression(b),
) -> bool where !intrinsics.type_is_matrix(T) {
	tolerance := abs_diff_tolerance(epsilon)
	return report_abs_diff(t, all_close(a, b, tolerance), a_expr, b_expr, tolerance.epsilon, a, b, loc)
}

expect_abs_diff_eq_matrix :: proc(
	t: ^testing.T,
	a, b: $M/matrix[$R, $C]$E,
	epsilon: Maybe(E) = nil,
	loc := #caller_location,
	a_expr := #caller_expression(a),
	b_expr := #caller_expression(b),
) -> bool {
	tolerance := abs_diff_tolerance(epsilon)
	return report_abs_diff(t, all_close(a, b, tolerance), a_expr, b_expr, tolerance.epsilon, a, b, loc)
}

// Expects `abs_diff_eq(a, b, epsilon)`.
expect_abs_diff_eq :: proc {
	expect_abs_diff_eq_values,
	expect_abs_diff_eq_matrix,
}

expect_relative_eq_values :: proc(
	t: ^testing.T,
	a, b: $T,
	epsilon: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
	max_relative: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
	loc := #caller_location,
	a_expr := #caller_expression(a),
	b_expr := #caller_expression(b),
) -> bool where !intrinsics.type_is_matrix(T) {
	tolerance := relative_tolerance(epsilon, max_relative)
	return report_relative(
		t,
		all_close(a, b, tolerance),
		a_expr,
		b_expr,
		tolerance.epsilon,
		tolerance.max_relative,
		a,
		b,
		loc,
	)
}

expect_relative_eq_matrix :: proc(
	t: ^testing.T,
	a, b: $M/matrix[$R, $C]$E,
	epsilon: Maybe(E) = nil,
	max_relative: Maybe(E) = nil,
	loc := #caller_location,
	a_expr := #caller_expression(a),
	b_expr := #caller_expression(b),
) -> bool {
	tolerance := relative_tolerance(epsilon, max_relative)
	return report_relative(
		t,
		all_close(a, b, tolerance),
		a_expr,
		b_expr,
		tolerance.epsilon,
		tolerance.max_relative,
		a,
		b,
		loc,
	)
}

// Expects `relative_eq(a, b, epsilon, max_relative)`.
expect_relative_eq :: proc {
	expect_relative_eq_values,
	expect_relative_eq_matrix,
}

expect_ulps_eq_values :: proc(
	t: ^testing.T,
	a, b: $T,
	epsilon: Maybe(intrinsics.type_elem_type(intrinsics.type_elem_type(T))) = nil,
	max_ulps := DEFAULT_MAX_ULPS,
	loc := #caller_location,
	a_expr := #caller_expression(a),
	b_expr := #caller_expression(b),
) -> bool where !intrinsics.type_is_matrix(T) {
	tolerance := ulps_tolerance(epsilon, max_ulps)
	return report_ulps(t, all_close(a, b, tolerance), a_expr, b_expr, tolerance.epsilon, tolerance.max_ulps, a, b, loc)
}

expect_ulps_eq_matrix :: proc(
	t: ^testing.T,
	a, b: $M/matrix[$R, $C]$E,
	epsilon: Maybe(E) = nil,
	max_ulps := DEFAULT_MAX_ULPS,
	loc := #caller_location,
	a_expr := #caller_expression(a),
	b_expr := #caller_expression(b),
) -> bool {
	tolerance := ulps_tolerance(epsilon, max_ulps)
	return report_ulps(t, all_close(a, b, tolerance), a_expr, b_expr, tolerance.epsilon, tolerance.max_ulps, a, b, loc)
}

// Expects `ulps_eq(a, b, epsilon, max_ulps)`.
expect_ulps_eq :: proc {
	expect_ulps_eq_values,
	expect_ulps_eq_matrix,
}

@(private = "file")
report_abs_diff :: proc(
	t: ^testing.T,
	ok: bool,
	a_expr, b_expr: string,
	epsilon, a, b: any,
	loc: runtime.Source_Code_Location,
) -> bool {
	return testing.expectf(
		t,
		ok,
		"assert_abs_diff_eq!(%s, %s, epsilon = %v)\n\n    left  = %v\n    right = %v\n",
		a_expr,
		b_expr,
		epsilon,
		a,
		b,
		loc = loc,
	)
}

@(private = "file")
report_relative :: proc(
	t: ^testing.T,
	ok: bool,
	a_expr, b_expr: string,
	epsilon, max_relative, a, b: any,
	loc: runtime.Source_Code_Location,
) -> bool {
	return testing.expectf(
		t,
		ok,
		"assert_relative_eq!(%s, %s, epsilon = %v, max_relative = %v)\n\n    left  = %v\n    right = %v\n",
		a_expr,
		b_expr,
		epsilon,
		max_relative,
		a,
		b,
		loc = loc,
	)
}

@(private = "file")
report_ulps :: proc(
	t: ^testing.T,
	ok: bool,
	a_expr, b_expr: string,
	epsilon: any,
	max_ulps: u32,
	a, b: any,
	loc: runtime.Source_Code_Location,
) -> bool {
	return testing.expectf(
		t,
		ok,
		"assert_ulps_eq!(%s, %s, epsilon = %v, max_ulps = %d)\n\n    left  = %v\n    right = %v\n",
		a_expr,
		b_expr,
		epsilon,
		max_ulps,
		a,
		b,
		loc = loc,
	)
}
