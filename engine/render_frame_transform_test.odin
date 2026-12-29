#+test
#+private file
package mln_engine

import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

SIZE :: mln_style.Size {
	width  = 300,
	height = 200,
}

// A location that must be valid.
lat_lng_of :: proc(t: ^testing.T, lat, lng: f64, loc := #caller_location) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lng)
	testing.expect(t, err == nil, loc = loc)
	return lat_lng
}

// The transform of `view`, which must be valid. Takes ownership of `view`.
transform_of :: proc(t: ^testing.T, view: Map_View, loc := #caller_location) -> Transform_Parameters {
	view := view
	defer map_view_destroy(&view)
	state, err := map_view_to_view(&view)
	defer view_destroy(&state)
	testing.expect(t, err == nil, loc = loc)
	return transform_parameters_make(&state)
}

// A view with padding, roll, pitch, bearing and a center altitude.
transform :: proc(t: ^testing.T) -> Transform_Parameters {
	viewport := VIEWPORT_DEFAULT
	viewport.padding = Edge_Insets {
		top    = 40.0,
		left   = 60.0,
		bottom = 10.0,
		right  = 0.0,
	}
	return transform_of(
		t,
		Map_View {
			camera = Camera {
				center = lat_lng_of(t, 40.7, -74.0),
				center_altitude = 30.0,
				focus = FOCUS_DEFAULT,
				zoom = 15.5,
				bearing = 25.0,
				pitch = 55.0,
				roll = 12.0,
				fov = 40.0,
			},
			extent = Logical_Extent{size = SIZE, scale_factor = 1.0},
			viewport = viewport,
			projection = view_projection_mercator(),
		},
	)
}

// `point`, of x and y in Web Mercator's 0 to 1 and z in meters, through
// `matrix_`: its pixel from the top left, and its clip z over w.
project :: proc(matrix_: matrix[4, 4]f64, point: [3]f64) -> (px, py, depth: f64) {
	p := glam.d_mat4_project_point3(matrix_, point)
	return support.midpoint(p.x, f64(1.0)) * f64(SIZE.width), (1.0 - p.y) / 2.0 * f64(SIZE.height), p.z
}

mercator :: proc(lat_lng: mln_style.Lat_Lng) -> [3]f64 {
	lat_lng := lat_lng
	point := mln_style.world_mapping_world_from_lat_lng(&mln_style.mercator, &lat_lng)
	return {point.x, point.y, 0.0}
}

@(test)
render__frame_transform__tests__the_matrix_puts_points_where_the_map_draws_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform(t)
	defer transform_parameters_destroy(&transform)
	projection := compute(&transform, 0.9, .Zero_To_One, false)
	for at in ([?][2]f64{{40.7, -74.0}, {40.703, -73.996}, {40.698, -74.004}, {40.705, -74.001}}) {
		lat_lng := lat_lng_of(t, at[0], at[1])
		expected := view_lat_lng_to_screen_coordinate(&transform.view, &lat_lng)
		x, y, _ := project(projection.matrix_, mercator(lat_lng))
		testkit.expect_abs_diff_eq(t, x, expected.x, epsilon = 1e-6)
		testkit.expect_abs_diff_eq(t, y, expected.y, epsilon = 1e-6)
	}
	// The padding moves the center, at its altitude, off the middle of the
	// view. The map scales meters at the camera's latitude, a little off
	// the center's.
	center := mercator(lat_lng_of(t, 40.7, -74.0))
	x, y, _ := project(projection.matrix_, {center.x, center.y, 30.0})
	testkit.expect_abs_diff_eq(t, x, 180.0, epsilon = 1e-2)
	testkit.expect_abs_diff_eq(t, y, 115.0, epsilon = 1e-2)
}

@(test)
render__frame_transform__tests__both_conventions_give_the_depth_of_the_3d_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform(t)
	defer transform_parameters_destroy(&transform)
	range_size := 0.99
	zero_to_one := compute(&transform, f32(range_size), .Zero_To_One, false)
	negative_one_to_one := compute(&transform, f32(range_size), .Negative_One_To_One, false)
	testing.expect_value(t, zero_to_one.clip_depth_range, mln_gfx.Clip_Depth_Range.Zero_To_One)
	testing.expect_value(t, negative_one_to_one.clip_depth_range, mln_gfx.Clip_Depth_Range.Negative_One_To_One)
	far_depth := zero_to_one.far_depth
	// A 3D layer's OpenGL matrix, as Metal, Vulkan, D3D12 and WebGPU draw
	// it, and as OpenGL does through `zero_to_one_clip_z`.
	world_size := world_size(view_scale(&transform.view))
	layer := glam.d_mat4_mul_mat4(
		transform.near_clipped_proj_matrix,
		glam.d_mat4_from_scale({world_size, world_size, 1.0}),
	)
	gl_layer := layer
	zero_to_one_clip_z(&gl_layer)
	center := mercator(lat_lng_of(t, 40.7, -74.0))
	for z in ([?]f64{0.0, 20.0, 150.0}) {
		point := [3]f64{center[0], center[1], z}
		_, _, layer_z := project(layer, point)
		_, _, gl_z := project(gl_layer, point)
		_, _, zero_to_one_z := project(zero_to_one.matrix_, point)
		_, _, negative_z := project(negative_one_to_one.matrix_, point)
		written := far_depth * layer_z
		testing.expectf(t, 0.0 <= written && written < far_depth, "%v", written)
		testkit.expect_abs_diff_eq(t, far_depth * (gl_z + 1.0) / 2.0, written, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, zero_to_one_z, written, epsilon = 1e-9)
		testkit.expect_abs_diff_eq(t, support.midpoint(negative_z, f64(1.0)), written, epsilon = 1e-9)
	}
	// Higher points are nearer the camera, which looks down on them.
	depth :: proc(matrix_: matrix[4, 4]f64, center: [3]f64, z: f64) -> f64 {
		_, _, depth := project(matrix_, {center[0], center[1], z})
		return depth
	}
	m := zero_to_one.matrix_
	testing.expect(
		t,
		depth(m, center, 150.0) < depth(m, center, 20.0) && depth(m, center, 20.0) < depth(m, center, 0.0),
	)
	testing.expect(t, zero_to_one.near_distance > 0.0 && zero_to_one.near_distance < zero_to_one.far_distance)
	testing.expect(t, !zero_to_one.globe)
}

// At high pitch the far plane, and the depth range with it, ends at the
// horizon, where the map does, below the top of the view.
@(test)
render__frame_transform__tests__the_depth_range_ends_at_the_horizon :: proc(t: ^testing.T) {
	testkit.begin(t)
	camera := CAMERA_DEFAULT
	camera.center = lat_lng_of(t, 0.0, -60.0)
	camera.zoom = 5.0
	camera.pitch = 85.0
	camera.fov = 40.0
	transform := transform_of(
		t,
		Map_View {
			camera = camera,
			extent = Logical_Extent{size = SIZE, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_mercator(),
		},
	)
	defer transform_parameters_destroy(&transform)
	projection := compute(&transform, 1.0, .Zero_To_One, false)
	testing.expect_value(t, projection.far_distance, view_far_z(&transform.view))
	// The ground north of the center: what is drawn below the horizon
	// is nearer than the far depth, and what is drawn above it is past.
	horizon_row := f64(SIZE.height) / 2.0 - view_mercator_horizon(&transform.view)
	past := 0
	for step in 0 ..< 8500 {
		_, row, depth := project(projection.matrix_, mercator(lat_lng_of(t, f64(step) / 100.0, -60.0)))
		if row > horizon_row {
			testing.expectf(t, depth < 1.0, "%v: %v", row, depth)
		} else if row < horizon_row - 1.0 {
			testing.expectf(t, row > 0.0 && depth > 1.0, "%v: %v", row, depth)
			past += 1
		}
	}
	testing.expect(t, past > 0)
}

@(test)
render__frame_transform__tests__a_steep_view_keeps_the_roofs_nearest_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	transform := transform_of(
		t,
		Map_View {
			camera = Camera {
				center = lat_lng_of(t, 0.0, 0.0),
				center_altitude = 0.0,
				focus = FOCUS_DEFAULT,
				zoom = 14.0,
				bearing = 0.0,
				pitch = 80.0,
				roll = 0.0,
				fov = 36.87,
			},
			extent = Logical_Extent{size = {512, 512}, scale_factor = 1.0},
			viewport = VIEWPORT_DEFAULT,
			projection = view_projection_mercator(),
		},
	)
	defer transform_parameters_destroy(&transform)
	eye := view_eye_position(&transform.view)
	testing.expectf(t, eye.z > 600.0, "%v", eye)
	// The roof of a 500 m building 300 m north of the eye, which the
	// bottom of the view looks down on.
	meters_per_world := mln_style.world_mapping_world_extent_meters(&mln_style.mercator)
	roof := [3]f64{eye.x, eye.y - 300.0 / meters_per_world, 500.0}
	world_size := world_size(view_scale(&transform.view))
	layer := glam.d_mat4_mul_mat4(
		transform.near_clipped_proj_matrix,
		glam.d_mat4_from_scale({world_size, world_size, 1.0}),
	)
	// In the lower half of the view, and past the plane where clip z is
	// 0, nearer than which the 3D layers drop what they draw.
	clip := glam.d_mat4_project_point3(layer, roof)
	testing.expectf(t, -1.0 <= clip.y && clip.y < 0.0, "%v", clip)
	testing.expectf(t, 0.0 <= clip.z && clip.z < 1.0, "%v", clip)
}

// Over terrain the frame's depth is the 3D projection's, and elsewhere the
// near-clipped one's; OpenGL's clip z is 0 at the harmonic mean of the planes.
@(test)
port__render__frame_transform__terrain_draws_with_the_3d_projection :: proc(t: ^testing.T) {
	testkit.begin(t)
	camera := CAMERA_DEFAULT
	camera.fov = 40.0
	map_view := Map_View {
		camera = camera,
		extent = Logical_Extent{size = SIZE, scale_factor = 1.0},
		viewport = VIEWPORT_DEFAULT,
		projection = view_projection_mercator(),
	}
	defer map_view_destroy(&map_view)
	view, err := map_view_to_view(&map_view)
	testing.expect(t, err == nil)
	defer view_destroy(&view)
	transform := Transform_Parameters {
		proj_matrix              = 2,
		near_clipped_proj_matrix = 3,
		near_clipped_near_z      = 4,
		view                     = view,
	}
	size := world_size(view_scale(&view))
	far := view_far_z(&view)
	for terrain in ([2]bool{false, true}) {
		scale := f64(2 if terrain else 3)
		near := view_near_z(&view) if terrain else 4
		projection := compute(&transform, 0.5, .Zero_To_One, terrain)
		testing.expect_value(t, projection.matrix_[0, 0], scale * size)
		testing.expect_value(t, projection.matrix_[1, 1], scale * size)
		testing.expect_value(t, projection.matrix_[2, 2], 0.5 * scale)
		testing.expect_value(t, projection.matrix_[3, 3], scale)
		testkit.expect_relative_eq(t, 1 / projection.near_distance, (1 / near + 1 / far) / 2, epsilon = 1e-12)
		testing.expect_value(t, projection.far_distance, far)
		testing.expect_value(t, projection.far_depth, 0.5)
		opengl := compute(&transform, 0.5, .Negative_One_To_One, terrain)
		testing.expect_value(t, opengl.matrix_[2, 2], scale)
		testing.expect_value(t, opengl.matrix_[2, 3], -scale)
	}
}
