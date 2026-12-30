package mln_plugins_space

// The starfield and panorama use the same orientation at infinity.

import "core:math"
import mln_plugin "mln:plugin_sdk"
import "mln:support"
import glam "mln:third_party/glam"

// A direction has w = 0, dropping the camera and tile translations. On a flat
// map express that same sphere in the local east, north, up frame at the center.
@(private = "file")
camera :: proc(frame: ^mln_plugin.Frame) -> (m: matrix[4, 4]f32, err: mln_plugin.Error) {
	view := mln_plugin.frame_view(frame)
	info := mln_plugin.view_info(view)
	if info.is_globe {
		tile_projection := mln_plugin.frame_tile_projection(
			frame,
			mln_plugin.Draw_Tile_Id(mln_plugin.tile_id_from_canonical(0, 0, 0)),
			{},
		) or_return
		return glam.mat4_from_cols_array(tile_projection.matrix_), nil
	}
	m = glam.mat4_from_cols_array(mln_plugin.frame_camera_relative_projection(frame, {0.0, 0.0, 0.0}, false))
	scale := glam.mat4_from_scale({1.0, -1.0, f32(mln_plugin.view_height_meters_per_world_unit(view))})
	local := glam.mat4_mul_mat4(
		glam.mat4_from_rotation_x(f32(math.to_radians(info.center.latitude))),
		glam.mat4_from_rotation_y(f32(-math.to_radians(info.center.longitude))),
	)
	return glam.mat4_mul_mat4(glam.mat4_mul_mat4(m, scale), local), nil
}

@(private)
projection :: proc(
	frame: ^mln_plugin.Frame,
	center: mln_plugin.Lat_Lng,
	roll: f32,
) -> (
	m: matrix[4, 4]f32,
	err: mln_plugin.Error,
) {
	rotation := glam.mat4_mul_mat4(
		glam.mat4_mul_mat4(
			glam.mat4_from_rotation_y(f32(math.to_radians(center.longitude))),
			glam.mat4_from_rotation_x(f32(-math.to_radians(center.latitude))),
		),
		glam.mat4_from_rotation_z(math.to_radians(roll)),
	)
	camera_ := camera(frame) or_return
	return glam.mat4_mul_mat4(camera_, rotation), nil
}

// A direction projects to (clip.x, clip.y, clip.w). Invert just those rows
// so that the near/far depth convention and camera translation drop out.
// The ray stays unnormalized until after interpolation across the quad.
@(private)
rays :: proc(projection: matrix[4, 4]f32) -> (inverse: matrix[4, 4]f32, ok: bool) {
	xyz :: proc(projection: matrix[4, 4]f32, index: int) -> [3]f32 {
		row, _ := glam.mat4_row(projection, index)
		return row.xyz
	}
	matrix_ := glam.mat3_transpose(glam.mat3_from_cols(xyz(projection, 0), xyz(projection, 1), xyz(projection, 3)))
	det := glam.mat3_determinant(matrix_)
	if det == 0.0 || !support.is_finite(det) {
		return {}, false
	}
	inverse_rows := glam.mat3_inverse(matrix_)
	if !glam.mat3_is_finite(inverse_rows) {
		return {}, false
	}
	return glam.mat4_from_mat3(inverse_rows), true
}
