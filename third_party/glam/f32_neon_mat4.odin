package mln_third_party_glam

import "mln:support"

// The products of a 4x4 matrix scale and add whole columns, in the order kept
// below; no product is fused.

#assert(size_of(matrix[4, 4]f32) == size_of([4][4]f32))
#assert(size_of(matrix[4, 4]f32) == size_of([16]f32))

// Creates a 4x4 matrix from four column vectors.
@(private, require_results)
mat4_from_cols :: proc "contextless" (x_axis, y_axis, z_axis, w_axis: [4]f32) -> matrix[4, 4]f32 {
	return transmute(matrix[4, 4]f32)[4][4]f32{x_axis, y_axis, z_axis, w_axis}
}

// The columns of `m`.
@(private, require_results)
mat4_cols :: proc "contextless" (m: matrix[4, 4]f32) -> [4][4]f32 {
	return transmute([4][4]f32)m
}

// Creates a 4x4 matrix from its elements in column major order.
@(require_results)
mat4_from_cols_array :: proc "contextless" (m: [16]f32) -> matrix[4, 4]f32 {
	return transmute(matrix[4, 4]f32)m
}

// The elements of `m` in column major order.
@(require_results)
mat4_to_cols_array :: proc "contextless" (m: matrix[4, 4]f32) -> [16]f32 {
	return transmute([16]f32)m
}

// The rotation part of the matrix of `rotation`, which should be normalized,
// as three columns.
@(private, require_results)
mat4_quat_to_axes :: proc "contextless" (rotation: quaternion128) -> (x_axis, y_axis, z_axis: [4]f32) {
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

// Creates an affine transformation matrix from the given 3D `scale`,
// `rotation` and `translation`.
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `mat4_transform_point3`.
//
// `rotation` should be normalized.
@(require_results)
mat4_from_scale_rotation_translation :: proc "contextless" (
	scale: [3]f32,
	rotation: quaternion128,
	translation: [3]f32,
) -> matrix[4, 4]f32 {
	x_axis, y_axis, z_axis := mat4_quat_to_axes(rotation)
	return mat4_from_cols(
		x_axis * scale.x,
		y_axis * scale.y,
		z_axis * scale.z,
		{translation.x, translation.y, translation.z, 1.0},
	)
}

// Creates an affine transformation matrix from the given 3x3 linear
// transformation matrix.
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `mat4_transform_point3`.
@(require_results)
mat4_from_mat3 :: proc "contextless" (m: matrix[3, 3]f32) -> matrix[4, 4]f32 {
	c := mat3_cols(m)
	return mat4_from_cols(
		{c[0].x, c[0].y, c[0].z, 0.0},
		{c[1].x, c[1].y, c[1].z, 0.0},
		{c[2].x, c[2].y, c[2].z, 0.0},
		{0, 0, 0, 1},
	)
}

// Creates an affine transformation matrix from the given 3D `translation`.
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `mat4_transform_point3`.
@(require_results)
mat4_from_translation :: proc "contextless" (translation: [3]f32) -> matrix[4, 4]f32 {
	return mat4_from_cols({1, 0, 0, 0}, {0, 1, 0, 0}, {0, 0, 1, 0}, {translation.x, translation.y, translation.z, 1.0})
}

// Creates an affine transformation matrix containing a 3D rotation around the
// x axis of `angle` (in radians).
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `mat4_transform_point3`.
@(require_results)
mat4_from_rotation_x :: proc "contextless" (angle: f32) -> matrix[4, 4]f32 {
	sina, cosa := support.sin_cos(angle)
	return mat4_from_cols({1, 0, 0, 0}, {0.0, cosa, sina, 0.0}, {0.0, -sina, cosa, 0.0}, {0, 0, 0, 1})
}

// Creates an affine transformation matrix containing a 3D rotation around the
// y axis of `angle` (in radians).
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `mat4_transform_point3`.
@(require_results)
mat4_from_rotation_y :: proc "contextless" (angle: f32) -> matrix[4, 4]f32 {
	sina, cosa := support.sin_cos(angle)
	return mat4_from_cols({cosa, 0.0, -sina, 0.0}, {0, 1, 0, 0}, {sina, 0.0, cosa, 0.0}, {0, 0, 0, 1})
}

// Creates an affine transformation matrix containing a 3D rotation around the
// z axis of `angle` (in radians).
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `mat4_transform_point3`.
@(require_results)
mat4_from_rotation_z :: proc "contextless" (angle: f32) -> matrix[4, 4]f32 {
	sina, cosa := support.sin_cos(angle)
	return mat4_from_cols({cosa, sina, 0.0, 0.0}, {-sina, cosa, 0.0, 0.0}, {0, 0, 1, 0}, {0, 0, 0, 1})
}

// Creates an affine transformation matrix containing the given 3D non-uniform
// `scale`.
//
// The resulting matrix can be used to transform 3D points and vectors. See
// `mat4_transform_point3`.
@(require_results)
mat4_from_scale :: proc "contextless" (scale: [3]f32) -> matrix[4, 4]f32 {
	return mat4_from_cols({scale.x, 0.0, 0.0, 0.0}, {0.0, scale.y, 0.0, 0.0}, {0.0, 0.0, scale.z, 0.0}, {0, 0, 0, 1})
}

// Returns the matrix row for the given `index`. `ok` is false when there is no
// such row.
@(require_results)
mat4_row :: proc "contextless" (m: matrix[4, 4]f32, index: int) -> (row: [4]f32, ok: bool) {
	if index < 0 || index > 3 {
		return
	}
	return {m[index, 0], m[index, 1], m[index, 2], m[index, 3]}, true
}

// Returns the determinant of `m`.
@(require_results)
mat4_determinant :: proc "contextless" (m: matrix[4, 4]f32) -> f32 {
	c := mat4_cols(m)
	m00, m01, m02, m03 := c[0].x, c[0].y, c[0].z, c[0].w
	m10, m11, m12, m13 := c[1].x, c[1].y, c[1].z, c[1].w
	m20, m21, m22, m23 := c[2].x, c[2].y, c[2].z, c[2].w
	m30, m31, m32, m33 := c[3].x, c[3].y, c[3].z, c[3].w

	a2323 := m22 * m33 - m23 * m32
	a1323 := m21 * m33 - m23 * m31
	a1223 := m21 * m32 - m22 * m31
	a0323 := m20 * m33 - m23 * m30
	a0223 := m20 * m32 - m22 * m30
	a0123 := m20 * m31 - m21 * m30

	return(
		m00 * (m11 * a2323 - m12 * a1323 + m13 * a1223) -
		m01 * (m10 * a2323 - m12 * a0323 + m13 * a0223) +
		m02 * (m10 * a1323 - m11 * a0323 + m13 * a0123) -
		m03 * (m10 * a1223 - m11 * a0223 + m12 * a0123) \
	)
}

// Transforms the given 3D vector as a point, a 4D vector whose `w` is `1.0`.
//
// `m` must be an affine transform: there is no perspective divide.
@(require_results)
mat4_transform_point3 :: proc "contextless" (m: matrix[4, 4]f32, rhs: [3]f32) -> [3]f32 {
	c := mat4_cols(m)
	res := c[0] * rhs.x
	res = c[1] * rhs.y + res
	res = c[2] * rhs.z + res
	res = c[3] + res
	return res.xyz
}

// Transforms a 4D vector.
@(require_results)
mat4_mul_vec4 :: proc "contextless" (m: matrix[4, 4]f32, rhs: [4]f32) -> [4]f32 {
	c := mat4_cols(m)
	res := c[0] * rhs.x
	res += c[1] * rhs.y
	res += c[2] * rhs.z
	res += c[3] * rhs.w
	return res
}

// Multiplies two 4x4 matrices.
@(require_results)
mat4_mul_mat4 :: proc "contextless" (m, rhs: matrix[4, 4]f32) -> matrix[4, 4]f32 {
	c := mat4_cols(rhs)
	return mat4_from_cols(
		mat4_mul_vec4(m, c[0]),
		mat4_mul_vec4(m, c[1]),
		mat4_mul_vec4(m, c[2]),
		mat4_mul_vec4(m, c[3]),
	)
}
