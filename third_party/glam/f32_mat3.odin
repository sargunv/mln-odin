package mln_third_party_glam

import "core:math/linalg"
import "mln:support"

#assert(size_of(matrix[3, 3]f32) == size_of([3][3]f32))

// Creates a 3x3 matrix from three column vectors.
@(require_results)
mat3_from_cols :: proc "contextless" (x_axis, y_axis, z_axis: [3]f32) -> matrix[3, 3]f32 {
	return transmute(matrix[3, 3]f32)[3][3]f32{x_axis, y_axis, z_axis}
}

// The columns of `m`.
@(private, require_results)
mat3_cols :: proc "contextless" (m: matrix[3, 3]f32) -> [3][3]f32 {
	return transmute([3][3]f32)m
}

// Creates a 3x3 matrix from a 4x4 matrix, discarding the 4th row and column.
@(require_results)
mat3_from_mat4 :: proc "contextless" (m: matrix[4, 4]f32) -> matrix[3, 3]f32 {
	c := mat4_cols(m)
	return mat3_from_cols(c[0].xyz, c[1].xyz, c[2].xyz)
}

// Creates a 3D rotation matrix from `angle` (in radians) around the z axis.
@(require_results)
mat3_from_rotation_z :: proc "contextless" (angle: f32) -> matrix[3, 3]f32 {
	sina, cosa := support.sin_cos(angle)
	return mat3_from_cols({cosa, sina, 0.0}, {-sina, cosa, 0.0}, {0, 0, 1})
}

// Returns `true` if, and only if, all elements are finite.
// If any element is either `NaN`, positive or negative infinity, this will
// return `false`.
@(require_results)
mat3_is_finite :: proc "contextless" (m: matrix[3, 3]f32) -> bool {
	c := mat3_cols(m)
	return vec3_is_finite(c[0]) && vec3_is_finite(c[1]) && vec3_is_finite(c[2])
}

// Returns the transpose of `m`.
@(require_results)
mat3_transpose :: proc "contextless" (m: matrix[3, 3]f32) -> matrix[3, 3]f32 {
	c := mat3_cols(m)
	return mat3_from_cols({c[0].x, c[1].x, c[2].x}, {c[0].y, c[1].y, c[2].y}, {c[0].z, c[1].z, c[2].z})
}

// Returns the determinant of `m`.
@(require_results)
mat3_determinant :: proc "contextless" (m: matrix[3, 3]f32) -> f32 {
	c := mat3_cols(m)
	return linalg.dot(c[0], linalg.cross(c[1], c[2]))
}

// Returns the inverse of `m`.
//
// If the matrix is not invertible the returned matrix will be invalid. The
// returned matrix will also be invalid if the inverse is not finite, which can
// happen when `m` contains very large or very small values.
@(require_results)
mat3_inverse :: proc "contextless" (m: matrix[3, 3]f32) -> matrix[3, 3]f32 {
	c := mat3_cols(m)
	tmp0 := linalg.cross(c[1], c[2])
	tmp1 := linalg.cross(c[2], c[0])
	tmp2 := linalg.cross(c[0], c[1])
	inv_det := 1.0 / linalg.dot(c[0], tmp0)
	return mat3_transpose(mat3_from_cols(tmp0 * inv_det, tmp1 * inv_det, tmp2 * inv_det))
}

// Transforms a 3D vector.
@(require_results)
mat3_mul_vec3 :: proc "contextless" (m: matrix[3, 3]f32, rhs: [3]f32) -> [3]f32 {
	c := mat3_cols(m)
	res := c[0] * rhs.x
	res += c[1] * rhs.y
	res += c[2] * rhs.z
	return res
}

// Negates each element of `m`. Odin's `-m` on a matrix computes `0 - m`, which
// leaves a `+0.0` element as it is; this flips every sign bit.
@(require_results)
mat3_neg :: proc "contextless" (m: matrix[3, 3]f32) -> matrix[3, 3]f32 {
	c := mat3_cols(m)
	return mat3_from_cols(-c[0], -c[1], -c[2])
}
