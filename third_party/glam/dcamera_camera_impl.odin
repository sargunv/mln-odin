package mln_third_party_glam

import "mln:support"

// The projection matrices that dcamera_rh_proj.odin wraps. Constants select the
// coordinate system convention:
//
// - `RH`: right-handed (`true`) or left-handed (`false`) view space
// - `ZO`: NDC Z maps to `[0, 1]` (`true`) or `[-1, 1]` (`false`)
// - `YFLIP`: NDC Y points down (`true`) or up (`false`)

// Builds a perspective projection matrix from FOV, aspect, and near/far
// planes.
@(private, require_results)
perspective :: proc "contextless" (
	$RH, $ZO, $YFLIP: bool,
	vertical_fov: f64,
	aspect_ratio: f64,
	near: f64,
	far: f64,
) -> matrix[4, 4]f64 {
	sin_fov, cos_fov := support.sin_cos(0.5 * vertical_fov)
	h := cos_fov / sin_fov
	xx := h / aspect_ratio
	yy := -h when YFLIP else h
	z_range_inv := 1.0 / (far - near)

	zz, tz, zw: f64
	when ZO && !RH {
		zz, tz, zw = far * z_range_inv, -near * far * z_range_inv, 1.0
	} else when !ZO && !RH {
		zz, tz, zw = (far + near) * z_range_inv, -2.0 * far * near * z_range_inv, 1.0
	} else when ZO && RH {
		zz, tz, zw = -far * z_range_inv, -near * far * z_range_inv, -1.0
	} else {
		zz, tz, zw = -(far + near) * z_range_inv, -2.0 * far * near * z_range_inv, -1.0
	}

	return d_mat4_from_cols({xx, 0.0, 0.0, 0.0}, {0.0, yy, 0.0, 0.0}, {0.0, 0.0, zz, zw}, {0.0, 0.0, tz, 0.0})
}

// Builds an orthographic projection from left, right, bottom, top, near, far
// bounds.
@(private, require_results)
orthographic :: proc "contextless" (
	$RH, $ZO, $YFLIP: bool,
	left: f64,
	right: f64,
	bottom: f64,
	top: f64,
	near: f64,
	far: f64,
) -> matrix[4, 4]f64 {
	width_inv := 1.0 / (right - left)
	height_inv := 1.0 / (top - bottom)
	depth_inv := 1.0 / (far - near)
	xx := width_inv + width_inv
	yy := -(height_inv + height_inv) when YFLIP else height_inv + height_inv
	zz: f64
	when RH && ZO {
		zz = -depth_inv
	} else when !RH && ZO {
		zz = depth_inv
	} else when RH && !ZO {
		zz = -2.0 * depth_inv
	} else {
		zz = 2.0 * depth_inv
	}
	tx := -(left + right) * width_inv
	ty := (top + bottom) * height_inv when YFLIP else -(top + bottom) * height_inv
	tz := -near * depth_inv when ZO else -(far + near) * depth_inv
	return d_mat4_from_cols({xx, 0.0, 0.0, 0.0}, {0.0, yy, 0.0, 0.0}, {0.0, 0.0, zz, 0.0}, {tx, ty, tz, 1.0})
}
