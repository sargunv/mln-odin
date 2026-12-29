package mln_engine

import "core:math/linalg"
import "mln:support"
import glam "mln:third_party/glam"

// The camera as a position and an orientation in Web Mercator space, the
// form that free camera options set and that the projection matrix is built
// from.

// The rotation of a camera with these angles, in radians: it turns `bearing`
// clockwise about the up axis, tilts `pitch` toward the horizon, then rolls.
@(private, require_results)
orientation_from_roll_pitch_bearing :: proc(roll, pitch, bearing: f64) -> quaternion256 {
	return glam.d_quat_mul_quat(
		glam.d_quat_mul_quat(
			glam.d_quat_from_axis_angle({0, 0, 1}, bearing),
			glam.d_quat_from_axis_angle({1, 0, 0}, -pitch),
		),
		glam.d_quat_from_axis_angle({0, 0, 1}, roll),
	)
}

// The roll, pitch and bearing of a camera that looks along `forward` with
// `right` and `up` at its sides, in radians. A camera looking straight down
// has no roll: its bearing takes it.
@(private = "file", require_results)
roll_pitch_bearing :: proc(forward, right, up: [3]f64) -> (roll, pitch, bearing: f64) {
	f01 := linalg.length(forward.xy)
	pitch = support.atan2(f01, -forward.z)
	if f01 > 1.0e-3 {
		bearing, roll = support.atan2(forward.x, -forward.y), -support.atan2(right.z, up.z)
	} else {
		bearing, roll = support.atan2(right.y, right.x), 0.0
	}
	return roll, pitch, bearing
}

// A camera's position, in Web Mercator units where the world is 1 wide
// (z included), and its orientation. It looks along -z toward the map, with
// y toward the south.
//
// The default is `CAMERA_POSE_DEFAULT`, not the zero value.
@(private)
Camera_Pose :: struct {
	position:    [3]f64,
	orientation: quaternion256,
}

// At the origin, with no rotation.
@(private)
CAMERA_POSE_DEFAULT :: Camera_Pose {
	position    = {},
	orientation = linalg.QUATERNIONF64_IDENTITY,
}

// A pose at `position` with the orientation of these angles, in radians.
@(private, require_results)
camera_pose_from_angles :: proc(position: [3]f64, roll, pitch, bearing: f64) -> Camera_Pose {
	return Camera_Pose{position = position, orientation = orientation_from_roll_pitch_bearing(roll, pitch, bearing)}
}

// The matrix from world space, in pixels at `scale` with z in meters of
// `pixels_per_meter` pixels, to camera space, with y down.
@(private, require_results)
camera_pose_world_to_camera :: proc(self: ^Camera_Pose, scale, pixels_per_meter: f64) -> matrix[4, 4]f64 {
	world_size_ := world_size(scale)
	flip := glam.d_mat4_from_scale({1.0, -1.0, 1.0})
	rotated := glam.d_mat4_mul_mat4(flip, glam.d_mat4_from_quat(glam.d_quat_conjugate(self.orientation)))
	moved := glam.d_mat4_mul_mat4(rotated, glam.d_mat4_from_translation(-self.position * world_size_))
	return glam.d_mat4_mul_mat4(moved, glam.d_mat4_from_scale({1.0, 1.0, pixels_per_meter}))
}

// The direction the camera looks, toward the map.
@(private, require_results)
camera_pose_forward :: proc(self: ^Camera_Pose) -> [3]f64 {
	return glam.d_quat_mul_vec3(self.orientation, {0, 0, -1})
}

@(private, require_results)
camera_pose_right :: proc(self: ^Camera_Pose) -> [3]f64 {
	return glam.d_quat_mul_vec3(self.orientation, {1, 0, 0})
}

// The camera's up direction. Mercator's y points south, so it is the
// rotated -y.
@(private, require_results)
camera_pose_up :: proc(self: ^Camera_Pose) -> [3]f64 {
	return glam.d_quat_mul_vec3(self.orientation, {0, -1, 0})
}

// The camera's orientation as `(roll, pitch, bearing)`, in radians.
@(private, require_results)
camera_pose_orientation_angles :: proc(self: ^Camera_Pose) -> (roll, pitch, bearing: f64) {
	return roll_pitch_bearing(camera_pose_forward(self), camera_pose_right(self), camera_pose_up(self))
}

// The orientation of a camera looking along `forward` with `up` above
// it, without the twist that a free orientation can have, or none if
// the two are parallel.
@(private, require_results)
camera_pose_orientation_from_frame :: proc(forward, up: [3]f64) -> (orientation: quaternion256, ok: bool) {
	right := linalg.cross(up, forward)
	if linalg.length(right) < 1e-15 {
		return {}, false
	}
	roll, pitch, bearing := roll_pitch_bearing(forward, right, up)
	return orientation_from_roll_pitch_bearing(roll, pitch, bearing), true
}
