package mln_engine

import mln_gfx "mln:gfx"
import glam "mln:third_party/glam"

// Where a frame drew the map, for a host that draws into the frame
// depth-tested against it.
//
// The renderer draws with OpenGL's projection matrices, whose clip z runs
// from -w to w. Metal, Vulkan, D3D12 and WebGPU clip z below 0, so their 3D
// layers write `depth_range_size * z / w` and drop what is nearer than the
// plane where z is 0. OpenGL's 3D layers draw through `zero_to_one_clip_z`
// to write the same depth, so the depth of a frame means one thing on every
// backend.

// The transform of a frame that drew with `transform`, its 3D layers into
// the depth range from 0 to `depth_range_size`, on a backend whose API's
// clip depth is `clip_depth_range`: the transform that writes the frame's
// depth. Over `terrain`, that's the 3D projection, which the surface and
// the layers standing on it draw with, and the near-clipped one elsewhere.
@(private, require_results)
compute :: proc(
	transform: ^Transform_Parameters,
	depth_range_size: f32,
	clip_depth_range: mln_gfx.Clip_Depth_Range,
	terrain: bool,
) -> Frame_Transform {
	state := &transform.view
	world_size := world_size(view_scale(state))
	proj_matrix := transform.proj_matrix if terrain else transform.near_clipped_proj_matrix
	world_to_clip := glam.d_mat4_mul_mat4(proj_matrix, glam.d_mat4_from_scale({world_size, world_size, 1.0}))
	far_depth := f64(depth_range_size)
	// Clip z over w from 0 to 1 is the 3D layers' depth over `far_depth`:
	// scale it to the depth, and on OpenGL map it to -1 to 1 again.
	z, w := glam.d_mat4_row(world_to_clip, 2), glam.d_mat4_row(world_to_clip, 3)
	row := far_depth * z if clip_depth_range == .Zero_To_One else 2.0 * far_depth * z - w
	glam.d_mat4_set_row(&world_to_clip, 2, row)
	near_distance, far_distance := view_volume_clip_distances(state, terrain)
	return {
		matrix_ = world_to_clip,
		clip_depth_range = clip_depth_range,
		near_distance = near_distance,
		far_distance = far_distance,
		far_depth = far_depth,
		globe = view_is_globe(state),
	}
}
