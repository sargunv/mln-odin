package mln_third_party_glam

import "mln:support"

// A scalar product is written `s * m`: Odin rejects `m * s` unless `s` is a
// constant. The matrix products, whose rounding depends on the order of the
// operations, are procs.
//
// `d_mat4_transform_point3` transforms a 3D point by an affine transform,
// `d_mat4_project_point3` by a projective one.

#assert(size_of(matrix[4, 4]f64) == size_of([16]f64))

// Creates a 4x4 matrix from four column vectors.
@(require_results)
d_mat4_from_cols :: proc "contextless" (x_axis, y_axis, z_axis, w_axis: [4]f64) -> matrix[4, 4]f64 {
	m: matrix[4, 4]f64
	m[0] = x_axis
	m[1] = y_axis
	m[2] = z_axis
	m[3] = w_axis
	return m
}

// The elements of `m` in column major order.
@(require_results)
d_mat4_to_cols_array :: proc "contextless" (m: matrix[4, 4]f64) -> [16]f64 {
	return transmute([16]f64)m
}

@(private = "file", require_results)
d_mat4_quat_to_axes :: proc "contextless" (rotation: quaternion256) -> (x_axis, y_axis, z_axis: [4]f64) {
	x, y, z, w := rotation.x, rotation.y, rotation.z, rotation.w
	x2 := x + x
	y2 := y + y
	z2 := z + z
	xx := x * x2
	xy := x * y2
	xz := x * z2
	yy := y * y2
	yz := y * z2
	zz := z * z2
	wx := w * x2
	wy := w * y2
	wz := w * z2

	x_axis = {1.0 - (yy + zz), xy + wz, xz - wy, 0.0}
	y_axis = {xy - wz, 1.0 - (xx + zz), yz + wx, 0.0}
	z_axis = {xz + wy, yz - wx, 1.0 - (xx + yy), 0.0}
	return
}

// Creates an affine transformation matrix from the given `rotation` quaternion,
// which should be normalized.
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `d_mat4_transform_point3`.
@(require_results)
d_mat4_from_quat :: proc "contextless" (rotation: quaternion256) -> matrix[4, 4]f64 {
	x_axis, y_axis, z_axis := d_mat4_quat_to_axes(rotation)
	return d_mat4_from_cols(x_axis, y_axis, z_axis, {0, 0, 0, 1})
}

// Creates an affine transformation matrix from the given 3D `translation`.
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `d_mat4_transform_point3`.
@(require_results)
d_mat4_from_translation :: proc "contextless" (translation: [3]f64) -> matrix[4, 4]f64 {
	return d_mat4_from_cols(
		{1.0, 0.0, 0.0, 0.0}, // the x axis
		{0.0, 1.0, 0.0, 0.0}, // the y axis
		{0, 0, 1, 0},
		{translation.x, translation.y, translation.z, 1.0},
	)
}

// Creates an affine transformation matrix containing a 3D rotation around the
// x axis of `angle` (in radians).
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `d_mat4_transform_point3`.
@(require_results)
d_mat4_from_rotation_x :: proc "contextless" (angle: f64) -> matrix[4, 4]f64 {
	sina, cosa := support.sin_cos(angle)
	return d_mat4_from_cols(
		{1.0, 0.0, 0.0, 0.0}, // the x axis
		{0.0, cosa, sina, 0.0},
		{0.0, -sina, cosa, 0.0},
		{0, 0, 0, 1},
	)
}

// Creates an affine transformation matrix containing a 3D rotation around the
// y axis of `angle` (in radians).
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `d_mat4_transform_point3`.
@(require_results)
d_mat4_from_rotation_y :: proc "contextless" (angle: f64) -> matrix[4, 4]f64 {
	sina, cosa := support.sin_cos(angle)
	return d_mat4_from_cols(
		{cosa, 0.0, -sina, 0.0},
		{0.0, 1.0, 0.0, 0.0}, // the y axis
		{sina, 0.0, cosa, 0.0},
		{0, 0, 0, 1},
	)
}

// Creates an affine transformation matrix containing a 3D rotation around the
// z axis of `angle` (in radians).
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `d_mat4_transform_point3`.
@(require_results)
d_mat4_from_rotation_z :: proc "contextless" (angle: f64) -> matrix[4, 4]f64 {
	sina, cosa := support.sin_cos(angle)
	return d_mat4_from_cols({cosa, sina, 0.0, 0.0}, {-sina, cosa, 0.0, 0.0}, {0, 0, 1, 0}, {0, 0, 0, 1})
}

// Creates an affine transformation matrix containing the given 3D non-uniform
// `scale`.
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `d_mat4_transform_point3`.
@(require_results)
d_mat4_from_scale :: proc "contextless" (scale: [3]f64) -> matrix[4, 4]f64 {
	return d_mat4_from_cols({scale.x, 0.0, 0.0, 0.0}, {0.0, scale.y, 0.0, 0.0}, {0.0, 0.0, scale.z, 0.0}, {0, 0, 0, 1})
}

// Returns the matrix row for the given `index`, which must be at most 3.
@(require_results)
d_mat4_row :: proc "contextless" (m: matrix[4, 4]f64, index: int) -> [4]f64 {
	return {m[index, 0], m[index, 1], m[index, 2], m[index, 3]}
}

// Sets the matrix row for the given `index`, which must be at most 3. Matrices
// are stored in column major order, so this writes to every column.
d_mat4_set_row :: proc "contextless" (m: ^matrix[4, 4]f64, index: int, row: [4]f64) {
	m[index, 0] = row.x
	m[index, 1] = row.y
	m[index, 2] = row.z
	m[index, 3] = row.w
}

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
d_mat4_is_finite :: proc "contextless" (m: matrix[4, 4]f64) -> bool {
	return d_vec4_is_finite(m[0]) && d_vec4_is_finite(m[1]) && d_vec4_is_finite(m[2]) && d_vec4_is_finite(m[3])
}

// Returns the inverse of `m`.
//
// If the matrix is not invertible the returned matrix will be invalid. The
// returned matrix will also be invalid if the inverse is not finite, which can
// happen when `m` contains very large or very small values. Use
// `d_mat4_try_inverse` to detect these cases.
@(require_results)
d_mat4_inverse :: proc "contextless" (m: matrix[4, 4]f64) -> matrix[4, 4]f64 {
	m00, m01, m02, m03 := m[0].x, m[0].y, m[0].z, m[0].w
	m10, m11, m12, m13 := m[1].x, m[1].y, m[1].z, m[1].w
	m20, m21, m22, m23 := m[2].x, m[2].y, m[2].z, m[2].w
	m30, m31, m32, m33 := m[3].x, m[3].y, m[3].z, m[3].w

	coef00 := m22 * m33 - m32 * m23
	coef02 := m12 * m33 - m32 * m13
	coef03 := m12 * m23 - m22 * m13

	coef04 := m21 * m33 - m31 * m23
	coef06 := m11 * m33 - m31 * m13
	coef07 := m11 * m23 - m21 * m13

	coef08 := m21 * m32 - m31 * m22
	coef10 := m11 * m32 - m31 * m12
	coef11 := m11 * m22 - m21 * m12

	coef12 := m20 * m33 - m30 * m23
	coef14 := m10 * m33 - m30 * m13
	coef15 := m10 * m23 - m20 * m13

	coef16 := m20 * m32 - m30 * m22
	coef18 := m10 * m32 - m30 * m12
	coef19 := m10 * m22 - m20 * m12

	coef20 := m20 * m31 - m30 * m21
	coef22 := m10 * m31 - m30 * m11
	coef23 := m10 * m21 - m20 * m11

	fac0 := [4]f64{coef00, coef00, coef02, coef03}
	fac1 := [4]f64{coef04, coef04, coef06, coef07}
	fac2 := [4]f64{coef08, coef08, coef10, coef11}
	fac3 := [4]f64{coef12, coef12, coef14, coef15}
	fac4 := [4]f64{coef16, coef16, coef18, coef19}
	fac5 := [4]f64{coef20, coef20, coef22, coef23}

	vec0 := [4]f64{m10, m00, m00, m00}
	vec1 := [4]f64{m11, m01, m01, m01}
	vec2 := [4]f64{m12, m02, m02, m02}
	vec3 := [4]f64{m13, m03, m03, m03}

	inv0 := vec1 * fac0 - vec2 * fac1 + vec3 * fac2
	inv1 := vec0 * fac0 - vec2 * fac3 + vec3 * fac4
	inv2 := vec0 * fac1 - vec1 * fac3 + vec3 * fac5
	inv3 := vec0 * fac2 - vec1 * fac4 + vec2 * fac5

	sign_a := [4]f64{1.0, -1.0, 1.0, -1.0}
	sign_b := [4]f64{-1.0, 1.0, -1.0, 1.0}

	inverse := d_mat4_from_cols(inv0 * sign_a, inv1 * sign_b, inv2 * sign_a, inv3 * sign_b)

	col0 := [4]f64{inverse[0].x, inverse[1].x, inverse[2].x, inverse[3].x}

	dot0 := m[0] * col0
	dot1 := dot0.x + dot0.y + dot0.z + dot0.w
	return d_mat4_mul_scalar(inverse, 1.0 / dot1)
}

// Returns the inverse of `m`. `ok` is false if the matrix is not invertible, or
// if the inverse is not finite.
@(require_results)
d_mat4_try_inverse :: proc "contextless" (m: matrix[4, 4]f64) -> (inverse: matrix[4, 4]f64, ok: bool) {
	inverse = d_mat4_inverse(m)
	if !d_mat4_is_finite(inverse) {
		return {}, false
	}
	return inverse, true
}

// Transforms the given 3D vector as a point, a 4D vector whose `w` is `1.0`,
// and divides the result by its `w`: `m` is a projective transform.
@(require_results)
d_mat4_project_point3 :: proc "contextless" (m: matrix[4, 4]f64, rhs: [3]f64) -> [3]f64 {
	res := m[0] * rhs.x
	res = m[1] * rhs.y + res
	res = m[2] * rhs.z + res
	res = m[3] + res
	return res.xyz / res.w
}

// Transforms the given 3D vector as a point, a 4D vector whose `w` is `1.0`.
//
// `m` must be an affine transform: there is no perspective divide. If `m`
// contains a perspective transform, or if you are unsure, use
// `d_mat4_project_point3`.
@(require_results)
d_mat4_transform_point3 :: proc "contextless" (m: matrix[4, 4]f64, rhs: [3]f64) -> [3]f64 {
	res := m[0] * rhs.x
	res = m[1] * rhs.y + res
	res = m[2] * rhs.z + res
	res = m[3] + res
	return res.xyz
}

// Transforms a 4D vector.
@(require_results)
d_mat4_mul_vec4 :: proc "contextless" (m: matrix[4, 4]f64, rhs: [4]f64) -> [4]f64 {
	res := m[0] * rhs.x
	res += m[1] * rhs.y
	res += m[2] * rhs.z
	res += m[3] * rhs.w
	return res
}

// Multiplies two 4x4 matrices: `m` times each column of `rhs`.
@(require_results)
d_mat4_mul_mat4 :: proc "contextless" (m, rhs: matrix[4, 4]f64) -> matrix[4, 4]f64 {
	return d_mat4_from_cols(
		d_mat4_mul_vec4(m, rhs[0]),
		d_mat4_mul_vec4(m, rhs[1]),
		d_mat4_mul_vec4(m, rhs[2]),
		d_mat4_mul_vec4(m, rhs[3]),
	)
}

// Multiplies a 4x4 matrix by a scalar, as `rhs * m` does.
@(require_results)
d_mat4_mul_scalar :: proc "contextless" (m: matrix[4, 4]f64, rhs: f64) -> matrix[4, 4]f64 {
	return d_mat4_from_cols(m[0] * rhs, m[1] * rhs, m[2] * rhs, m[3] * rhs)
}

// Converts `m` to f32, element by element.
@(require_results)
d_mat4_as_mat4 :: proc "contextless" (m: matrix[4, 4]f64) -> matrix[4, 4]f32 {
	return (matrix[4, 4]f32)(m)
}

// `m^ = d_mat4_mul_mat4(m^, rhs)`.
d_mat4_mul_assign :: proc "contextless" (m: ^matrix[4, 4]f64, rhs: matrix[4, 4]f64) {
	m^ = d_mat4_mul_mat4(m^, rhs)
}
