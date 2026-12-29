package mln_third_party_glam

import "core:math"
import "core:math/linalg"
import "mln:support"

// Creates a new rotation quaternion.
//
// This should generally not be called manually unless you know what you are
// doing. Use one of the other constructors instead such as
// `d_quat_from_axis_angle`. The identity is `linalg.QUATERNIONF64_IDENTITY`.
//
// Preconditions: this function does not check if the input is normalized, it is
// up to the user to provide normalized input or to normalize the resulting
// quaternion.
@(require_results)
d_quat_from_xyzw :: proc "contextless" (x, y, z, w: f64) -> quaternion256 {
	return quaternion(x = x, y = y, z = z, w = w)
}

// Creates a rotation quaternion from an array.
//
// Preconditions: this function does not check if the input is normalized, it is
// up to the user to provide normalized input or to normalize the resulting
// quaternion.
@(require_results)
d_quat_from_array :: proc "contextless" (a: [4]f64) -> quaternion256 {
	return d_quat_from_xyzw(a[0], a[1], a[2], a[3])
}

// Creates a new rotation quaternion from a 4D vector.
//
// Preconditions: this function does not check if the input is normalized, it is
// up to the user to provide normalized input or to normalize the resulting
// quaternion.
@(require_results)
d_quat_from_vec4 :: proc "contextless" (v: [4]f64) -> quaternion256 {
	return quaternion(x = v.x, y = v.y, z = v.z, w = v.w)
}

// Create a quaternion for a normalized rotation `axis` and `angle` (in
// radians).
//
// The axis must be a unit vector.
@(require_results)
d_quat_from_axis_angle :: proc "contextless" (axis: [3]f64, angle: f64) -> quaternion256 {
	s, c := support.sin_cos(angle * 0.5)
	v := axis * s
	return d_quat_from_xyzw(v.x, v.y, v.z, c)
}

// Converts `q` to `[x, y, z, w]`.
@(require_results)
d_quat_to_array :: proc "contextless" (q: quaternion256) -> [4]f64 {
	return {q.x, q.y, q.z, q.w}
}

// Returns the quaternion conjugate of `q`. For a unit quaternion the
// conjugate is also the inverse.
@(require_results)
d_quat_conjugate :: proc "contextless" (q: quaternion256) -> quaternion256 {
	return quaternion(x = -q.x, y = -q.y, z = -q.z, w = q.w)
}

// Returns the inverse of a normalized quaternion.
//
// Typically quaternion inverse returns the conjugate of a normalized
// quaternion. Because `q` is assumed to already be unit length this method
// *does not* normalize before returning the conjugate.
@(require_results)
d_quat_inverse :: proc "contextless" (q: quaternion256) -> quaternion256 {
	return d_quat_conjugate(q)
}

// Computes the dot product of `q` and `rhs`. The dot product is equal to the
// cosine of the angle between two quaternion rotations.
@(require_results)
d_quat_dot :: proc "contextless" (q, rhs: quaternion256) -> f64 {
	return linalg.dot(d_vec4_from_d_quat(q), d_vec4_from_d_quat(rhs))
}

// Computes the length of `q`.
@(require_results)
d_quat_length :: proc "contextless" (q: quaternion256) -> f64 {
	return linalg.length(d_vec4_from_d_quat(q))
}

// Computes the squared length of `q`.
//
// This is faster than the length, as it takes no square root.
@(require_results)
d_quat_length_squared :: proc "contextless" (q: quaternion256) -> f64 {
	return linalg.length2(d_vec4_from_d_quat(q))
}

// Returns `q` normalized to length 1.0.
//
// For valid results, `q` must _not_ be of length zero.
@(require_results)
d_quat_normalize :: proc "contextless" (q: quaternion256) -> quaternion256 {
	return d_quat_from_vec4(d_vec4_normalize(d_vec4_from_d_quat(q)))
}

// Returns `true` if, and only if, all elements are finite. If any element is
// either `NaN`, positive or negative infinity, this will return `false`.
@(require_results)
d_quat_is_finite :: proc "contextless" (q: quaternion256) -> bool {
	return d_vec4_is_finite(d_vec4_from_d_quat(q))
}

// Returns `true` if any elements are `NaN`.
@(require_results)
d_quat_is_nan :: proc "contextless" (q: quaternion256) -> bool {
	return d_vec4_is_nan(d_vec4_from_d_quat(q))
}

// Performs a spherical linear interpolation between `q` and `end` based on
// the value `s`.
//
// When `s` is `0.0`, the result will be equal to `q`. When `s` is `1.0`, the
// result will be equal to `end`.
@(require_results)
d_quat_slerp :: proc "contextless" (q, end: quaternion256, s: f64) -> quaternion256 {
	end := end
	// http://number-none.com/product/Understanding%20Slerp,%20Then%20Not%20Using%20It/

	// Note that a rotation can be represented by two quaternions: `q` and
	// `-q`. The slerp path between `q` and `end` will be different from the
	// path between `-q` and `end`. One path will take the long way around and
	// one will take the short way. In order to correct for this, the `dot`
	// product between `q` and `end` should be positive. If the `dot`
	// product is negative, slerp between `q` and `-end`.
	dot := d_quat_dot(q, end)
	if dot < 0.0 {
		end = d_quat_neg(end)
		dot = -dot
	}

	DOT_THRESHOLD :: 1.0 - math.F64_EPSILON
	if dot > DOT_THRESHOLD {
		// if above threshold perform linear interpolation to avoid divide by zero
		return d_quat_normalize(d_quat_add(d_quat_mul_f64(q, 1.0 - s), d_quat_mul_f64(end, s)))
	}

	theta := f64_math_acos_approx(dot)
	scale1 := math.sin(theta * (1.0 - s))
	scale2 := math.sin(theta * s)
	theta_sin := math.sin(theta)
	return d_quat_mul_f64(d_quat_add(d_quat_mul_f64(q, scale1), d_quat_mul_f64(end, scale2)), 1.0 / theta_sin)
}

// Multiplies two quaternions. If they each represent a rotation, the result
// will represent the combined rotation.
//
// Note that due to floating point rounding the result may not be perfectly
// normalized.
@(require_results)
d_quat_mul_quat :: proc "contextless" (q, rhs: quaternion256) -> quaternion256 {
	x0, y0, z0, w0 := q.x, q.y, q.z, q.w
	x1, y1, z1, w1 := rhs.x, rhs.y, rhs.z, rhs.w
	return d_quat_from_xyzw(
		w0 * x1 + x0 * w1 + y0 * z1 - z0 * y1,
		w0 * y1 - x0 * z1 + y0 * w1 + z0 * x1,
		w0 * z1 + x0 * y1 - y0 * x1 + z0 * w1,
		w0 * w1 - x0 * x1 - y0 * y1 - z0 * z1,
	)
}

// Multiplies a quaternion and a 3D vector, returning the rotated vector.
@(require_results)
d_quat_mul_vec3 :: proc "contextless" (q: quaternion256, rhs: [3]f64) -> [3]f64 {
	w := q.w
	b := [3]f64{q.x, q.y, q.z}
	b2 := linalg.dot(b, b)
	return rhs * (w * w - b2) + b * (linalg.dot(rhs, b) * 2.0) + linalg.cross(b, rhs) * (w * 2.0)
}

// Adds two quaternions. The sum is not guaranteed to be normalized.
//
// Note that addition is not the same as combining the rotations represented by
// the two quaternions! That corresponds to multiplication.
@(require_results)
d_quat_add :: proc "contextless" (q, rhs: quaternion256) -> quaternion256 {
	return d_quat_from_vec4(d_vec4_from_d_quat(q) + d_vec4_from_d_quat(rhs))
}

// Multiplies a quaternion by a scalar value. The product is not guaranteed to
// be normalized.
@(require_results)
d_quat_mul_f64 :: proc "contextless" (q: quaternion256, rhs: f64) -> quaternion256 {
	return d_quat_from_vec4(d_vec4_from_d_quat(q) * rhs)
}

// `q` times -1.
@(require_results)
d_quat_neg :: proc "contextless" (q: quaternion256) -> quaternion256 {
	return d_quat_mul_f64(q, -1.0)
}

// `{x, y, z, w}`.
@(private = "file", require_results)
d_vec4_from_d_quat :: #force_inline proc "contextless" (q: quaternion256) -> [4]f64 {
	return transmute([4]f64)q
}
