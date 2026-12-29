package mln_third_party_glam

// The length of a quaternion is that of a `[4]f32`: see `dot4`.

// Creates a new rotation quaternion.
//
// This should generally not be called manually unless you know what you are
// doing. The identity is `linalg.QUATERNIONF32_IDENTITY`.
//
// Preconditions: this function does not check if the input is normalized, it is
// up to the user to provide normalized input or to normalize the resulting
// quaternion.
@(require_results)
quat_from_xyzw :: proc "contextless" (x, y, z, w: f32) -> quaternion128 {
	return quaternion(x = x, y = y, z = z, w = w)
}

// Creates a new rotation quaternion from a 4D vector.
//
// Preconditions: this function does not check if the input is normalized, it is
// up to the user to provide normalized input or to normalize the resulting
// quaternion.
@(require_results)
quat_from_vec4 :: proc "contextless" (v: [4]f32) -> quaternion128 {
	return quaternion(x = v.x, y = v.y, z = v.z, w = v.w)
}

// Computes the squared length of `q`.
//
// This is faster than the length, as it takes no square root.
@(require_results)
quat_length_squared :: proc "contextless" (q: quaternion128) -> f32 {
	return vec4_length_squared(vec4_from_quat(q))
}

// Returns `q` normalized to length 1.0.
//
// For valid results, `q` must _not_ be of length zero.
@(require_results)
quat_normalize :: proc "contextless" (q: quaternion128) -> quaternion128 {
	return quat_from_vec4(vec4_normalize(vec4_from_quat(q)))
}

// `{x, y, z, w}`.
@(private, require_results)
vec4_from_quat :: proc "contextless" (q: quaternion128) -> [4]f32 {
	return {q.x, q.y, q.z, q.w}
}
