package mln_third_party_glam

// A scalar product is written `s * m`: Odin rejects `m * s` unless `s` is a
// constant.

// Creates a 2x2 matrix from two column vectors.
@(require_results)
d_mat2_from_cols :: proc "contextless" (x_axis, y_axis: [2]f64) -> matrix[2, 2]f64 {
	m: matrix[2, 2]f64
	m[0] = x_axis
	m[1] = y_axis
	return m
}

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
d_mat2_is_finite :: proc "contextless" (m: matrix[2, 2]f64) -> bool {
	return d_vec2_is_finite(m[0]) && d_vec2_is_finite(m[1])
}

// Returns the determinant of `m`.
@(require_results)
d_mat2_determinant :: proc "contextless" (m: matrix[2, 2]f64) -> f64 {
	x_axis, y_axis := m[0], m[1]
	return x_axis.x * y_axis.y - x_axis.y * y_axis.x
}

// Returns the inverse of `m`.
//
// If the matrix is not invertible the returned matrix will be invalid. The
// returned matrix will also be invalid if the inverse is not finite, which can
// happen when `m` contains very large or very small values.
@(require_results)
d_mat2_inverse :: proc "contextless" (m: matrix[2, 2]f64) -> matrix[2, 2]f64 {
	x_axis, y_axis := m[0], m[1]
	inv_det := 1.0 / d_mat2_determinant(m)
	return d_mat2_from_cols({y_axis.y * inv_det, x_axis.y * -inv_det}, {y_axis.x * -inv_det, x_axis.x * inv_det})
}

// Transforms a 2D vector.
@(require_results)
d_mat2_mul_vec2 :: proc "contextless" (m: matrix[2, 2]f64, rhs: [2]f64) -> [2]f64 {
	x_axis, y_axis := m[0], m[1]
	return {(x_axis.x * rhs.x) + (y_axis.x * rhs.y), (x_axis.y * rhs.x) + (y_axis.y * rhs.y)}
}
