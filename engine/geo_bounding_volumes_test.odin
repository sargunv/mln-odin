#+test
#+private file
package mln_engine

import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

@(test)
geo__bounding_volumes__bounding_volumes_test__the_distance_to_an_aabb_is_zero_inside_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	aabb := Bounding_Volumes_Aabb {
		min = {-1.0, -1.0, -1.0},
		max = {1.0, 1.0, 1.0},
	}

	testing.expect_value(t, bounding_volumes_aabb_distance_xyz(&aabb, {0.5, -0.5, 0.5}), [3]f64{0.0, 0.0, 0.0})
	testing.expect_value(t, bounding_volumes_aabb_distance_xyz(&aabb, {1.0, 1.0, 1.0}), [3]f64{0.0, 0.0, 0.0})
	testing.expect_value(t, bounding_volumes_aabb_distance_xyz(&aabb, {0.0, 10.0, 0.0}), [3]f64{0.0, 9.0, 0.0})
	testing.expect_value(t, bounding_volumes_aabb_distance_xyz(&aabb, {-2.0, -2.0, -4.0}), [3]f64{1.0, 1.0, 3.0})
}

@(test)
geo__bounding_volumes__bounding_volumes_test__aabbs_intersect_where_they_overlap :: proc(t: ^testing.T) {
	testkit.begin(t)
	aabb0 := Bounding_Volumes_Aabb {
		min = {1.0, 0.0, 0.0},
		max = {3.0, 2.0, 1.0},
	}
	aabb1 := Bounding_Volumes_Aabb {
		min = {2.5, 1.5, -1.0},
		max = {6.0, 2.5, 1.0},
	}
	aabb2 := Bounding_Volumes_Aabb {
		min = {3.5, -2.0, -2.0},
		max = {5.0, 1.0, -1.5},
	}
	aabb3 := Bounding_Volumes_Aabb {
		min = {0.5, -1.0, -1.0},
		max = {6.5, 3.0, 4.0},
	}

	testing.expect(t, bounding_volumes_aabb_intersects(&aabb0, &aabb1))
	testing.expect(t, !bounding_volumes_aabb_intersects(&aabb0, &aabb2))
	testing.expect(t, !bounding_volumes_aabb_intersects(&aabb1, &aabb2))
	testing.expect(t, bounding_volumes_aabb_intersects(&aabb3, &aabb0))
	testing.expect(t, bounding_volumes_aabb_intersects(&aabb3, &aabb1))
	testing.expect(t, !bounding_volumes_aabb_intersects(&aabb3, &aabb2))
}

@(test)
geo__bounding_volumes__bounding_volumes_test__a_frustum_from_a_projection_matrix_has_its_corners_and_planes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	inv_proj_matrix := unwrap_inverse(t, glam.opengl_perspective(math.PI / 2.0, 1.0, 0.1, 100.0))

	frustum := frustum_from_inv_proj_matrix(&inv_proj_matrix, 1.0, 0.0, false, nil)

	expected_points := [8][3]f64 {
		{-0.1, 0.1, -0.1},
		{0.1, 0.1, -0.1},
		{0.1, -0.1, -0.1},
		{-0.1, -0.1, -0.1},
		{-100.0, 100.0, -100.0},
		{100.0, 100.0, -100.0},
		{100.0, -100.0, -100.0},
		{-100.0, -100.0, -100.0},
	}

	expected_planes := [6][4]f64 {
		{0.0, -0.707, 0.707, 0.0},
		{-0.707, 0.0, 0.707, 0.0},
		{0.707, 0.0, 0.707, 0.0},
		{0.0, 0.707, 0.707, 0.0},
		{0.0, 0.0, 1.0, 0.1},
		{0.0, 0.0, -1.0, -100.0},
	}

	actual_points: [8][3]f64
	for v, i in &frustum.points {
		actual_points[i] = glam.d_vec3_round(v * 10.0) / 10.0
	}
	actual_planes: [6][4]f64
	for v, i in &frustum.planes {
		actual_planes[i] = glam.d_vec4_round(v * 1000.0) / 1000.0
	}

	testing.expect_value(t, actual_points, expected_points)
	testing.expect_value(t, actual_planes, expected_planes)
}

// Fails the test when `m` has no inverse.
unwrap_inverse :: proc(t: ^testing.T, m: matrix[4, 4]f64, loc := #caller_location) -> matrix[4, 4]f64 {
	inverse, ok := glam.d_mat4_try_inverse(m)
	if !ok {
		testing.fail_now(t, "the matrix is not invertible", loc)
	}
	return inverse
}

create_test_frustum :: proc(t: ^testing.T, fovy, aspect_ratio, z_near, z_far, elevation, bearing: f64) -> Frustum {
	// A complete projection matrix from world space to clip space.
	proj := glam.opengl_perspective(fovy, aspect_ratio, z_near, z_far)
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_scale({1.0, -1.0, 1.0}))
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({0.0, 0.0, elevation}))
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_rotation_z(bearing))

	inv_proj := unwrap_inverse(t, proj)
	return frustum_from_inv_proj_matrix(&inv_proj, 1.0, 0.0, false, nil)
}

// Looking straight down from 5 units up, the frustum's footprint on the
// plane z = 0 spans ±5: boxes within it are contained, and boxes across its
// edge intersect it.
@(test)
geo__bounding_volumes__bounding_volumes_test__a_frustum_contains_or_intersects_boxes_on_its_footprint :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		min_, max_: [2]f64,
		expected:   Intersection_Result,
	}
	cases := [?]Case {
		{{-1.0, -1.0}, {1.0, 1.0}, .Contains},
		{{-5.0, -5.0}, {5.0, 5.0}, .Contains},
		{{-5.0, -5.0}, {-4.0, -2.0}, .Contains},
		{{-6.0, -6.0}, {6.0, 6.0}, .Intersects},
		{{-6.0, -6.0}, {-4.5, -4.5}, .Intersects},
	}
	frustum := create_test_frustum(t, math.PI / 2.0, 1.0, 0.1, 100.0, -5.0, 0.0)
	for c_ in cases {
		aabb := Bounding_Volumes_Aabb {
			min = {c_.min_.x, c_.min_.y, 0.0},
			max = {c_.max_.x, c_.max_.y, 0.0},
		}
		result := frustum_intersects(&frustum, &aabb)
		testing.expectf(t, result == c_.expected, "expected %v, got %v: %v", c_.expected, result, aabb)
	}
}

@(test)
geo__bounding_volumes__bounding_volumes_test__aabb_touching_the_frustum_is_separate_from_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	frustum := create_test_frustum(t, math.PI / 2.0, 1.0, 0.1, 100.0, -5.0, 0.0)

	// At a corner and along an edge, from outside.
	corner := Bounding_Volumes_Aabb {
		min = {-6.0, -6.0, 0.0},
		max = {-5.0, -5.0, 0.0},
	}
	edge := Bounding_Volumes_Aabb {
		min = {5.0, -1.0, 0.0},
		max = {6.0, 1.0, 0.0},
	}
	testing.expect_value(t, frustum_intersects(&frustum, &corner), Intersection_Result.Separate)
	testing.expect_value(t, frustum_intersects(&frustum, &edge), Intersection_Result.Separate)
	// From inside, the frustum still contains it.
	inside := Bounding_Volumes_Aabb {
		min = {4.0, -1.0, 0.0},
		max = {5.0, 1.0, 0.0},
	}
	testing.expect_value(t, frustum_intersects(&frustum, &inside), Intersection_Result.Contains)
}

@(test)
geo__bounding_volumes__bounding_volumes_test__aabb_one_pixel_inside_the_frustum_far_from_the_origin_intersects_it :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// In tile units at zoom 25 near the antimeridian, where a pixel is
	// 1/512: the frustum's footprint spans x ± 5.
	x := f64(u32(1) << 25)
	proj := glam.opengl_perspective(math.PI / 2.0, 1.0, 0.1, 100.0)
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_scale({1.0, -1.0, 1.0}))
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({-x, 0.0, -5.0}))
	inv_proj := unwrap_inverse(t, proj)
	frustum := frustum_from_inv_proj_matrix(&inv_proj, 1.0, 0.0, false, nil)

	overlapping := Bounding_Volumes_Aabb {
		min = {x + 5.0 - 1.0 / 512.0, -1.0, 0.0},
		max = {x + 6.0, 1.0, 0.0},
	}
	touching := Bounding_Volumes_Aabb {
		min = {x + 5.0, -1.0, 0.0},
		max = {x + 6.0, 1.0, 0.0},
	}
	testing.expect_value(t, frustum_intersects(&frustum, &overlapping), Intersection_Result.Intersects)
	testing.expect_value(t, frustum_intersects(&frustum, &touching), Intersection_Result.Separate)
}

@(test)
geo__bounding_volumes__bounding_volumes_test__aabb_with_height_reaches_into_the_frustum :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Looking straight down from 5 units up, the frustum's footprint on the
	// plane z = 0 spans ±5, and widens below it.
	frustum := create_test_frustum(t, math.PI / 2.0, 1.0, 0.1, 100.0, -5.0, 0.0)

	flat := Bounding_Volumes_Aabb {
		min = {6.0, -1.0, 0.0},
		max = {7.0, 1.0, 0.0},
	}
	deep := Bounding_Volumes_Aabb {
		min = {6.0, -1.0, -10.0},
		max = {7.0, 1.0, 0.0},
	}
	testing.expect_value(t, frustum_intersects(&frustum, &flat), Intersection_Result.Separate)
	testing.expect_value(t, frustum_intersects(&frustum, &deep), Intersection_Result.Intersects)
	testing.expect_value(t, frustum_intersects_precise(&frustum, &deep, false), Intersection_Result.Intersects)

	within := Bounding_Volumes_Aabb {
		min = {-1.0, -1.0, -10.0},
		max = {1.0, 1.0, 0.0},
	}
	testing.expect_value(t, frustum_intersects(&frustum, &within), Intersection_Result.Contains)
}

// The quick test can report a box beside a turned frustum's corner as
// intersecting it; the precise one finds them separate.
@(test)
geo__bounding_volumes__bounding_volumes_test__the_precise_test_separates_a_box_the_quick_one_cannot :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	frustum := create_test_frustum(t, math.PI / 2.0, 1.0, 0.1, 100.0, -5.0, math.PI / 4.0)
	aabb := Bounding_Volumes_Aabb {
		min = {-10.0, 10.0, 0.0},
		max = {10.0, 12.0, 0.0},
	}
	testing.expect_value(t, frustum_intersects(&frustum, &aabb), Intersection_Result.Intersects)
	testing.expect_value(t, frustum_intersects_precise(&frustum, &aabb, false), Intersection_Result.Separate)
}

@(test)
geo__bounding_volumes__bounding_volumes_test__pushing_the_far_plane_moves_the_far_corners_along_their_rays :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A camera at the origin looking down -Z, its far plane at Z = -100.
	proj := glam.d_mat4_mul_mat4(
		glam.opengl_perspective(math.PI / 2.0, 1.0, 0.1, 100.0),
		glam.d_mat4_from_scale({1.0, -1.0, 1.0}),
	)
	inv_proj := unwrap_inverse(t, proj)
	frustum := frustum_from_inv_proj_matrix(&inv_proj, 1.0, 0.0, false, nil)
	far_side :: proc(frustum: ^Frustum) -> f64 {
		return linalg.dot(frustum.planes[5], [4]f64{0.0, 0.0, -105.0, 1.0})
	}
	testing.expect(t, far_side(&frustum) < 0.0)

	pushed := frustum_with_far_plane_pushed(&frustum, 10.0, {})

	for before, i in frustum.points[4:] {
		after := pushed.points[4 + i]
		testkit.expect_abs_diff_eq(t, after, before * 1.1, epsilon = 1e-6)
	}
	testing.expect(t, slice.equal(frustum.points[:4], pushed.points[:4]))
	// A point 5 past the old far plane is inside the new one.
	testing.expect(t, far_side(&pushed) > 0.0)
}

// A map's projection, as a `View` builds it: from world pixels of a world
// `world_size` wide, with z in meters at `pixels_per_meter`, to clip space,
// for a camera `camera_to_center` pixels from the center, pitched toward
// -y on screen.
map_projection :: proc(world_size, pixels_per_meter, pitch, bearing: f64) -> matrix[4, 4]f64 {
	camera_to_center := 500.0
	proj := glam.opengl_perspective(math.PI / 4.0, 1.0, 1.0, 4000.0)
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_scale({1.0, -1.0, 1.0}))
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({0.0, 0.0, -camera_to_center}))
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_rotation_x(pitch))
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_rotation_z(bearing))
	proj = glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_translation({-world_size / 2.0, -world_size / 2.0, 0.0}))
	return glam.d_mat4_mul_mat4(proj, glam.d_mat4_from_scale({1.0, 1.0, pixels_per_meter}))
}

@(test)
geo__bounding_volumes__bounding_volumes_test__metres_frustum_agrees_with_the_tile_unit_frustum_on_flat_boxes :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world_size := 512.0 * support.powi(f64(2.0), 14)
	for case_ in ([?][2]f64{{0.0, 0.0}, {1.0, 0.3}, {1.3, -2.0}}) {
		pitch, bearing := case_[0], case_[1]
		inv_proj := unwrap_inverse(t, map_projection(world_size, 0.25, pitch, bearing))
		tiles := frustum_from_inv_proj_matrix(&inv_proj, world_size, 14.0, false, nil)
		metres := frustum_from_inv_proj_matrix_metres(&inv_proj, world_size, 14.0)
		center := 8192.0
		separate, contained := 0, 0
		// Boxes a fraction off the tile grid, so none touches a plane.
		for i in -12 ..< 12 {
			for j in -12 ..< 12 {
				min_ := [3]f64{center + f64(i) * 0.37 + 0.011, center + f64(j) * 0.41 + 0.013, 0.0}
				aabb := Bounding_Volumes_Aabb {
					min = min_,
					max = min_ + {0.3, 0.3, 0.0},
				}
				result := frustum_intersects(&tiles, &aabb)
				testing.expectf(t, result == frustum_intersects(&metres, &aabb), "pitch %v, box %v", pitch, aabb)
				separate += int(result == .Separate)
				contained += int(result == .Contains)
			}
		}
		testing.expectf(
			t,
			separate > 0 && contained > 0,
			"pitch %v: %d separate, %d contained",
			pitch,
			separate,
			contained,
		)
	}
}

@(test)
geo__bounding_volumes__bounding_volumes_test__raised_box_below_the_bottom_edge_is_kept_and_raising_does_not_keep_one_past_the_top :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	world_size := 512.0 * support.powi(f64(2.0), 14)
	pixels_per_meter := 0.25
	pitch := 1.0
	inv_proj := unwrap_inverse(t, map_projection(world_size, pixels_per_meter, pitch, 0.0))
	frustum := frustum_from_inv_proj_matrix_metres(&inv_proj, world_size, 14.0)
	center := 8192.0
	// The camera's height in meters, and the side of the center it is on,
	// where the bottom edge of the view is.
	camera_height := 500.0 * math.cos(pitch) / pixels_per_meter
	near_y := 0.0
	for point in frustum.points[:4] {
		near_y += point.y
	}
	near_y /= 4.0
	toward_camera := support.signum(near_y - center)

	// Boxes a tenth of a tile long in a strip along the line of sight, from
	// `depth` up to `height` meters.
	Strip :: struct {
		center:        f64,
		toward_camera: f64,
	}
	strip :: proc(s: Strip, step: int, depth, height: f64) -> Bounding_Volumes_Aabb {
		y := s.center + s.toward_camera * f64(step) * 0.1
		return Bounding_Volumes_Aabb {
			min = {s.center - 0.05, support.min_num(y, y + s.toward_camera * 0.1), depth},
			max = {s.center + 0.05, support.max_num(y, y + s.toward_camera * 0.1), height},
		}
	}
	visible :: proc(frustum: ^Frustum, aabb: Bounding_Volumes_Aabb) -> bool {
		aabb := aabb
		return frustum_intersects(frustum, &aabb) != .Separate
	}
	s := Strip{center, toward_camera}
	testing.expect(t, visible(&frustum, strip(s, 0, 0.0, 0.0)))
	bottom, bottom_found := 0, false
	for step in 0 ..< 100 {
		if !visible(&frustum, strip(s, step, 0.0, 0.0)) {
			bottom, bottom_found = step, true
			break
		}
	}
	if !testing.expect(t, bottom_found, "a box below the bottom edge") {
		return
	}
	top, top_found := 0, false
	for step in 0 ..< 100 {
		if !visible(&frustum, strip(s, -step, 0.0, 0.0)) {
			top, top_found = -step, true
			break
		}
	}
	if !testing.expect(t, top_found, "a box past the top edge") {
		return
	}

	// Raised ground rises into view from below the bottom edge; ground as
	// far below sea level stays out.
	height := camera_height * 0.8
	testing.expect(t, visible(&frustum, strip(s, bottom, 0.0, height)))
	testing.expect(t, !visible(&frustum, strip(s, bottom, -height, 0.0)))
	// Past the top edge, raised ground only climbs further out of view.
	for step in top - 20 ..= top {
		testing.expectf(t, !visible(&frustum, strip(s, step, 0.0, height)), "step %d", step)
	}
	// Ground above the camera is behind it.
	testing.expect(t, !visible(&frustum, strip(s, 0, camera_height * 1.5, camera_height * 2.0)))
}

@(test)
geo__bounding_volumes__bounding_volumes_test__a_camera_looking_straight_down_at_the_globe_sees_up_to_its_horizon :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	// A camera `height` from the unit sphere's center along `up`, looking
	// straight down: its horizon circle lies on the plane `1 / height` from
	// the center, `height - 1 / height` from the camera. The view direction
	// and the horizon's normal differ only in rounding.
	for step in 0 ..= 180 {
		angle := f64(step) * math.PI / 360.0
		for height in ([?]f64{1.01, 1.2, 1.5, 2.0, 4.0}) {
			up := [3]f64{0.0, math.cos(angle), math.sin(angle)}
			horizon_normal := up * 3.0
			horizon := [4]f64{horizon_normal.x, horizon_normal.y, horizon_normal.z, -3.0 / height}
			view := glam.d_vec3_normalize(
				[3]f64{0.0, -math.sin(math.PI / 2.0 - angle), -math.cos(math.PI / 2.0 - angle)},
			)
			near := [4]f64{view.x, view.y, view.z, height}
			distance := ideal_near_far_plane_distance(horizon, near)
			expected := height - 1.0 / height
			testkit.expect_abs_diff_eq(t, distance, expected, epsilon = 1e-9)
		}
	}
}
