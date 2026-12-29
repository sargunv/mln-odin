package mln_engine

import "core:c/libc"
import "core:math"
import "core:math/linalg"
import "mln:support"
import glam "mln:third_party/glam"

@(private = "file")
ray_plane_intersection :: proc(origin, direction: [3]f64, plane: [4]f64) -> (distance: f64, ok: bool) {
	normal := plane.xyz
	along := linalg.dot(direction, normal)
	if along == 0.0 {
		return 0, false
	}
	return (-linalg.dot(origin, normal) - plane.w) / along, true
}

// Where a point is from a plane, as `ax + by + cz + d`.
@(private = "file")
Plane_Side :: enum {
	Inside,
	// On the plane, within `rounding`.
	On,
	Outside,
}

@(private = "file")
plane_side :: proc(plane, point: [4]f64, rounding: f64) -> Plane_Side {
	distance := linalg.dot(plane, point)
	if distance > rounding {
		return .Inside
	}
	if distance < -rounding {
		return .Outside
	}
	return .On
}

@(private = "file")
plane_through :: proc(p0, p1, p2: [3]f64) -> [4]f64 {
	n := glam.d_vec3_normalize(linalg.cross(p0 - p1, p2 - p1))
	return {n.x, n.y, n.z, -linalg.dot(n, p1)}
}

// The distance from the near plane to the point of the horizon circle
// farthest along the view direction.
@(private)
ideal_near_far_plane_distance :: proc(horizon_plane, near_plane: [4]f64) -> f64 {
	view := near_plane.xyz
	horizon_length := linalg.length(horizon_plane.xyz)
	horizon_normal := horizon_plane.xyz / horizon_length
	horizon_distance := horizon_plane.w / horizon_length
	circle_radius := math.sqrt(1.0 - horizon_distance * horizon_distance)
	circle_center := horizon_normal * -horizon_distance
	// The farthest point is `circle_radius` from the center along the view's
	// projection onto the circle's plane, `projected` long, which puts it
	// `circle_radius * projected` farther along the view. The projection
	// isn't normalized: looking straight down, it is rounding noise, whose
	// direction would put the point anywhere on the circle.
	projected := linalg.length(view - horizon_normal * linalg.dot(view, horizon_normal))
	return linalg.dot(view, circle_center) + circle_radius * projected + near_plane.w
}

// Moves the far corners in along the frustum's edges until the far plane
// reaches no further than the horizon. The near corners are the first four.
@(private = "file")
adjust_far_plane_by_horizon_plane :: proc(corners: ^[8][3]f64, near_plane_indices: [3]int, horizon_plane: [4]f64) {
	NEAR_OFFSET :: 0
	FAR_OFFSET :: 4
	ray_lengths: [4]f64
	ray_directions: [4][3]f64
	max_distance := 0.0
	for i in 0 ..< 4 {
		ray := corners[i + FAR_OFFSET] - corners[i + NEAR_OFFSET]
		ray_lengths[i] = linalg.length(ray)
		ray_directions[i] = ray / ray_lengths[i]
	}
	for i in 0 ..< 4 {
		distance, intersects := ray_plane_intersection(corners[i + NEAR_OFFSET], ray_directions[i], horizon_plane)
		// Rays parallel to the horizon or pointing away from it keep their
		// length.
		length := distance if intersects && distance >= 0.0 else ray_lengths[i]
		max_distance = support.max_num(max_distance, length)
	}
	a, b, c_ := near_plane_indices[0], near_plane_indices[1], near_plane_indices[2]
	near_plane := plane_through(corners[a], corners[b], corners[c_])
	// The rays make the same angle with the near plane at all four corners.
	ideal := ideal_near_far_plane_distance(horizon_plane, near_plane)
	max_distance = support.min_num(max_distance, ideal / linalg.dot(ray_directions[0], near_plane.xyz))
	for i in 0 ..< 4 {
		corners[i + FAR_OFFSET] =
			corners[i + NEAR_OFFSET] + ray_directions[i] * support.min_num(max_distance, ray_lengths[i])
	}
}

// The least (`x`) and the greatest (`y`) of `points` along `axis`, from
// `origin`.
@(private = "file")
project_points_to_axis :: proc(points: [][3]f64, origin, axis: [3]f64) -> [2]f64 {
	min_ := max(f64)
	max_ := -max(f64)

	for point in points {
		projected_point := linalg.dot(point - origin, axis)
		min_ = support.min_num(projected_point, min_)
		max_ = support.max_num(projected_point, max_)
	}

	return {min_, max_}
}

@(private)
Intersection_Result :: enum {
	Separate,
	Intersects,
	Contains,
}

// An axis-aligned box.
@(private)
Bounding_Volumes_Aabb :: struct {
	min: [3]f64,
	max: [3]f64,
}

@(private, require_results)
bounding_volumes_aabb_closest_point :: proc(self: ^Bounding_Volumes_Aabb, point: [3]f64) -> [3]f64 {
	return glam.d_vec3_max(glam.d_vec3_min(point, self.max), self.min)
}

// The distance along each axis from `point` to the box, 0 on the axes
// where the point is within it.
@(private, require_results)
bounding_volumes_aabb_distance_xyz :: proc(self: ^Bounding_Volumes_Aabb, point: [3]f64) -> [3]f64 {
	return linalg.abs(bounding_volumes_aabb_closest_point(self, point) - point)
}

// The box's corners: those at its minimum z, then those at its maximum.
@(private = "file")
bounding_volumes_aabb_corners :: proc(self: ^Bounding_Volumes_Aabb) -> [8][3]f64 {
	min_, max_ := self.min, self.max
	return {
		{min_.x, min_.y, min_.z},
		{max_.x, min_.y, min_.z},
		{max_.x, max_.y, min_.z},
		{min_.x, max_.y, min_.z},
		{min_.x, min_.y, max_.z},
		{max_.x, min_.y, max_.z},
		{max_.x, max_.y, max_.z},
		{min_.x, max_.y, max_.z},
	}
}

// How many of the first `bounding_volumes_aabb_corners` are distinct: four
// for a flat box, as its corners repeat.
@(private = "file")
bounding_volumes_aabb_corner_count :: proc(self: ^Bounding_Volumes_Aabb) -> int {
	return 4 if self.min.z == self.max.z else 8
}

@(private, require_results)
bounding_volumes_aabb_intersects :: proc(self, aabb: ^Bounding_Volumes_Aabb) -> bool {
	all_le :: proc(a, b: [3]f64) -> bool {
		return a.x <= b.x && a.y <= b.y && a.z <= b.z
	}
	return all_le(self.min, aabb.max) && all_le(aabb.min, self.max)
}

// Named indices of `Frustum.points`.
@(private = "file")
NEAR_TL :: 0
@(private = "file")
NEAR_TR :: 1
@(private = "file")
NEAR_BR :: 2
@(private = "file")
NEAR_BL :: 3
@(private = "file")
FAR_TL :: 4
@(private = "file")
FAR_TR :: 5
@(private = "file")
FAR_BR :: 6
@(private = "file")
FAR_BL :: 7

// An axis, and the frustum's least (`x`) and greatest (`y`) extent along it.
@(private = "file")
Projection :: struct {
	axis:       [3]f64,
	projection: [2]f64,
}

@(private)
Frustum :: struct {
	bounds:      Bounding_Volumes_Aabb,
	points:      [8][3]f64,
	planes:      [6][4]f64,
	// The separating axes the box's edges along x, then y, then z make with
	// the frustum's edges, each with the frustum's extent along it.
	projections: [18]Projection,
}

// The separating axes from a box's edges along x and y. A box with height
// adds the ones from its edges along z.
@(private = "file")
FLAT_BOX_AXES :: 12

@(private, require_results)
frustum_make :: proc(points: [8][3]f64, planes: [6][4]f64) -> Frustum {
	points := points
	x_bounds := project_points_to_axis(points[:], {}, {1, 0, 0})
	y_bounds := project_points_to_axis(points[:], {}, {0, 1, 0})
	z_bounds := project_points_to_axis(points[:], {}, {0, 0, 1})

	bounds := Bounding_Volumes_Aabb {
		min = {x_bounds.x, y_bounds.x, z_bounds.x},
		max = {x_bounds.y, y_bounds.y, z_bounds.y},
	}

	// Precompute a set of separating axis candidates for precise intersection
	// tests. Remaining axes not covered in basic intersection tests are: axis[]
	// = (edges of aabb) x (edges of frustum)
	frustum_edges := [?][3]f64 {
		points[NEAR_BR] - points[NEAR_BL],
		points[NEAR_TL] - points[NEAR_BL],
		points[FAR_TL] - points[NEAR_TL],
		points[FAR_TR] - points[NEAR_TR],
		points[FAR_BR] - points[NEAR_BR],
		points[FAR_BL] - points[NEAR_BL],
	}

	projections: [18]Projection
	for box_edge, i in ([?][3]f64{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}) {
		for edge, j in frustum_edges {
			axis := linalg.cross(box_edge, edge)
			projections[i * len(frustum_edges) + j] = {
				axis       = axis,
				projection = project_points_to_axis(points[:], points[0], axis),
			}
		}
	}

	return {bounds = bounds, points = points, planes = planes, projections = projections}
}

// The frustum that `inv_proj` takes clip space's cube to, in the tile
// units of `zoom`. With `horizon_plane`, the far plane is pulled in to
// the horizon so nothing behind it counts as visible.
@(private, require_results)
frustum_from_inv_proj_matrix :: proc(
	inv_proj: ^matrix[4, 4]f64,
	world_size, zoom: f64,
	flipped_y: bool,
	horizon_plane: Maybe([4]f64),
) -> Frustum {
	// Not `pow(2, zoom)`: its result differs for 0.2% of zooms.
	scale := libc.exp2(zoom)
	corners := frustum_clip_corners(inv_proj)
	for &corner in corners {
		corner = corner / world_size * scale
	}
	return frustum_from_corners(corners, flipped_y, horizon_plane)
}

// The frustum that `inv_proj` takes clip space's cube to, with x and y
// in the tile units of `zoom` and z left in the units `inv_proj` gives
// it, meters for a map's projection matrix. Boxes tested against it
// take the same units.
@(private, require_results)
frustum_from_inv_proj_matrix_metres :: proc(inv_proj: ^matrix[4, 4]f64, world_size, zoom: f64) -> Frustum {
	// `exp2`, as in `frustum_from_inv_proj_matrix`.
	scale := libc.exp2(zoom)
	corners := frustum_clip_corners(inv_proj)
	for &corner in corners {
		xy := corner / world_size * scale
		corner = {xy.x, xy.y, corner.z}
	}
	return frustum_from_corners(corners, false, nil)
}

// The corners of clip space's cube through `inv_proj`.
@(private = "file")
frustum_clip_corners :: proc(inv_proj: ^matrix[4, 4]f64) -> [8][3]f64 {
	// The frustum's corners in normalized clip space.
	clip_corners := [8][3]f64 {
		{-1.0, 1.0, -1.0},
		{1.0, 1.0, -1.0},
		{1.0, -1.0, -1.0},
		{-1.0, -1.0, -1.0},
		{-1.0, 1.0, 1.0},
		{1.0, 1.0, 1.0},
		{1.0, -1.0, 1.0},
		{-1.0, -1.0, 1.0},
	}
	for &corner in clip_corners {
		corner = glam.d_mat4_project_point3(inv_proj^, corner)
	}
	return clip_corners
}

@(private = "file")
frustum_from_corners :: proc(corners: [8][3]f64, flipped_y: bool, horizon_plane: Maybe([4]f64)) -> Frustum {
	corners := corners
	frustum_plane_point_indices := [6][3]int {
		{NEAR_BL, NEAR_BR, FAR_BR}, // bottom
		{NEAR_TL, NEAR_BL, FAR_BL}, // left
		{NEAR_BR, NEAR_TR, FAR_TR}, // right
		{NEAR_TL, FAR_TL, FAR_TR}, // top
		{NEAR_TL, NEAR_TR, NEAR_BR}, // near
		{FAR_BR, FAR_TR, FAR_TL}, // far
	}

	if flipped_y {
		for &tri in frustum_plane_point_indices {
			tri[1], tri[2] = tri[2], tri[1]
		}
	}

	if plane, ok := horizon_plane.?; ok {
		adjust_far_plane_by_horizon_plane(&corners, frustum_plane_point_indices[4], plane)
	}

	planes: [6][4]f64
	for tri, i in frustum_plane_point_indices {
		planes[i] = plane_through(corners[tri[0]], corners[tri[1]], corners[tri[2]])
	}
	return frustum_make(corners, planes)
}

// A conservative intersection test by the separating axis theorem: it
// may report an intersection where there is none (in under 1% of cases)
// for speed. A box that only touches the frustum is separate from it,
// and one that touches it from inside is within it.
@(private, require_results)
frustum_intersects :: proc(self: ^Frustum, aabb: ^Bounding_Volumes_Aabb) -> Intersection_Result {
	// Each frustum plane together with 3 major axes define the separating
	// axes.
	if !bounding_volumes_aabb_intersects(&self.bounds, aabb) {
		return .Separate
	}

	corners := bounding_volumes_aabb_corners(aabb)
	corner_points: [8][4]f64
	for corner, i in corners {
		corner_points[i] = {corner.x, corner.y, corner.z, 1.0}
	}
	aabb_points := corner_points[:bounding_volumes_aabb_corner_count(aabb)]

	fully_inside := true

	// A plane is placed as precisely as the coordinates of the points it
	// passes through, which along each axis are as large as the frustum's.
	magnitude: [3]f64
	for point in self.points {
		magnitude = glam.d_vec3_max(magnitude, linalg.abs(point))
	}
	for plane in self.planes {
		rounding := 1e-12 * linalg.dot(linalg.abs(plane.xyz), magnitude)
		inside, outside := false, false
		for point in aabb_points {
			side := plane_side(plane, point, rounding)
			inside ||= side == .Inside
			outside ||= side == .Outside
		}
		if !inside {
			// Separating axis found, no intersection
			return .Separate
		}
		if outside {
			fully_inside = false
		}
	}

	return .Contains if fully_inside else .Intersects
}

// A precise intersection test by the separating axis theorem. With
// `edge_cases_only`, it tests only the axes that `frustum_intersects`
// doesn't.
@(private, require_results)
frustum_intersects_precise :: proc(
	self: ^Frustum,
	aabb: ^Bounding_Volumes_Aabb,
	edge_cases_only: bool,
) -> Intersection_Result {
	if !edge_cases_only && frustum_intersects(self, aabb) == .Separate {
		return .Separate
	}

	corners := bounding_volumes_aabb_corners(aabb)
	aabb_points := corners[:bounding_volumes_aabb_corner_count(aabb)]
	axes := FLAT_BOX_AXES if aabb.min.z == aabb.max.z else len(self.projections)

	// For a precise SAT-test all edge cases needs to be covered
	// Projections of the frustum on separating axis candidates have been precomputed already
	for &proj in self.projections[:axes] {
		projected_aabb := project_points_to_axis(aabb_points, self.points[0], proj.axis)
		projected_frustum := &proj.projection

		if projected_frustum.y < projected_aabb.x || projected_frustum.x > projected_aabb.y {
			return .Separate
		}
	}

	return .Intersects
}

// This frustum with its far plane `distance` farther from `camera`. Each
// far corner moves along its ray from the camera to the moved plane, so
// the frustum stays a pyramid.
@(private, require_results)
frustum_with_far_plane_pushed :: proc(self: ^Frustum, distance: f64, camera: [3]f64) -> Frustum {
	FAR :: 5
	normal := self.planes[FAR].xyz
	points := self.points
	for &point in points[FAR_TL:FAR_BL + 1] {
		ray := point - camera
		// The plane's normal points back into the frustum.
		ray_dot_normal := linalg.dot(ray, normal)
		if ray_dot_normal < -1e-9 {
			point += ray * (distance / -ray_dot_normal)
		}
	}
	planes := self.planes
	planes[FAR].w += distance
	return frustum_make(points, planes)
}
