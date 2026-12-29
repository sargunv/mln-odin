package mln_third_party_glam

import "core:math/linalg"
import "mln:support"

// A scalar product is written `s * m`: Odin rejects `m * s` unless `s` is a
// constant.

// Creates a 3x3 matrix from three column vectors.
@(require_results)
d_mat3_from_cols :: proc "contextless" (x_axis, y_axis, z_axis: [3]f64) -> matrix[3, 3]f64 {
	m: matrix[3, 3]f64
	m[0] = x_axis
	m[1] = y_axis
	m[2] = z_axis
	return m
}

// Creates a 3D rotation matrix from `angle` (in radians) around the x axis.
@(require_results)
d_mat3_from_rotation_x :: proc "contextless" (angle: f64) -> matrix[3, 3]f64 {
	sina, cosa := support.sin_cos(angle)
	return d_mat3_from_cols({1, 0, 0}, {0.0, cosa, sina}, {0.0, -sina, cosa})
}

// Creates a 3D rotation matrix from `angle` (in radians) around the y axis.
@(require_results)
d_mat3_from_rotation_y :: proc "contextless" (angle: f64) -> matrix[3, 3]f64 {
	sina, cosa := support.sin_cos(angle)
	return d_mat3_from_cols({cosa, 0.0, -sina}, {0, 1, 0}, {sina, 0.0, cosa})
}

// Creates a 3D rotation matrix from `angle` (in radians) around the z axis.
@(require_results)
d_mat3_from_rotation_z :: proc "contextless" (angle: f64) -> matrix[3, 3]f64 {
	sina, cosa := support.sin_cos(angle)
	return d_mat3_from_cols({cosa, sina, 0.0}, {-sina, cosa, 0.0}, {0, 0, 1})
}

// Returns the matrix row for the given `index`, which must be at most 2.
@(require_results)
d_mat3_row :: proc "contextless" (m: matrix[3, 3]f64, index: int) -> [3]f64 {
	return {m[index, 0], m[index, 1], m[index, 2]}
}

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
d_mat3_is_finite :: proc "contextless" (m: matrix[3, 3]f64) -> bool {
	return d_vec3_is_finite(m[0]) && d_vec3_is_finite(m[1]) && d_vec3_is_finite(m[2])
}

// Returns the transpose of `m`.
@(require_results)
d_mat3_transpose :: proc "contextless" (m: matrix[3, 3]f64) -> matrix[3, 3]f64 {
	x_axis, y_axis, z_axis := m[0], m[1], m[2]
	return d_mat3_from_cols(
		{x_axis.x, y_axis.x, z_axis.x},
		{x_axis.y, y_axis.y, z_axis.y},
		{x_axis.z, y_axis.z, z_axis.z},
	)
}

// Returns the inverse of `m` or zero if the matrix is not
// invertible, or if the inverse is not finite.
@(require_results)
d_mat3_inverse_or_zero :: proc "contextless" (m: matrix[3, 3]f64) -> matrix[3, 3]f64 {
	x_axis, y_axis, z_axis := m[0], m[1], m[2]
	tmp0 := linalg.cross(y_axis, z_axis)
	tmp1 := linalg.cross(z_axis, x_axis)
	tmp2 := linalg.cross(x_axis, y_axis)
	inv_det := 1.0 / linalg.dot(x_axis, tmp0)
	inverse := d_mat3_transpose(d_mat3_from_cols(tmp0 * inv_det, tmp1 * inv_det, tmp2 * inv_det))
	return inverse if d_mat3_is_finite(inverse) else {}
}

// Transforms a 3D vector.
@(require_results)
d_mat3_mul_vec3 :: proc "contextless" (m: matrix[3, 3]f64, rhs: [3]f64) -> [3]f64 {
	res := m[0] * rhs.x
	res += m[1] * rhs.y
	res += m[2] * rhs.z
	return res
}

// Multiplies two 3x3 matrices: `m` times each column of `rhs`.
@(require_results)
d_mat3_mul_mat3 :: proc "contextless" (m, rhs: matrix[3, 3]f64) -> matrix[3, 3]f64 {
	return d_mat3_from_cols(d_mat3_mul_vec3(m, rhs[0]), d_mat3_mul_vec3(m, rhs[1]), d_mat3_mul_vec3(m, rhs[2]))
}
