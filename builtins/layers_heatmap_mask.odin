package mln_builtins

import "core:math"
import "core:math/linalg"
import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Cut a fallback tile's input to the parts that its descendants leave it.
// A kernel can still spread past the cut, including into an empty tile.

// The maximum signed distance (before division by W) of a box to each viewport side.
// A negative component puts the entire box outside.
@(private = "file", require_results)
sides :: proc(matrix_: matrix[4, 4]f32, center, half: [3]f32) -> [4]f32 {
	x, _ := glam.mat4_row(matrix_, 0)
	y, _ := glam.mat4_row(matrix_, 1)
	w, _ := glam.mat4_row(matrix_, 3)
	distances: [4]f32
	for plane, i in ([4][4]f32{w + x, w - x, w + y, w - y}) {
		distances[i] =
			linalg.dot(plane, [4]f32{center.x, center.y, center.z, 1.0}) + linalg.dot(linalg.abs(plane.xyz), half)
	}
	return distances
}

// The rectangle in tile units, left, top, right and bottom, of the part `part` of a
// tile's mask; not ok for one too small to hold any point.
@(private, require_results)
part_rect :: proc(part: mln_style.Canonical_Tile_ID) -> (rect: [4]i16, ok: bool) {
	edge :: proc(x: u32, z: u8) -> i16 {
		return i16((i64(x) * i64(mln_style.EXTENT)) >> z)
	}
	rect = {edge(part.x, part.z), edge(part.y, part.z), edge(part.x + 1, part.z), edge(part.y + 1, part.z)}
	return rect, rect[0] < rect[2] && rect[1] < rect[3]
}

// The rectangles of `mask`, the mask of the tile `id`, whose heat may reach the
// screen: kernels reach `reach` pixels from their centers, so one centered outside
// the viewport can still reach into it. Rectangles are kept whole so that the mesh
// stays reusable as the camera moves. Returns temp memory.
@(private, require_results)
visible_bounds :: proc(
	mask: ^mln_engine.Tile_Mask,
	id: mln_engine.Unwrapped_Tile_ID,
	frame: ^mln_engine.Layer_Frame,
	reach: f32,
) -> [][4]i16 {
	Globe :: struct {
		matrix_: matrix[4, 4]f32,
		anchor:  [3]f64,
		angle:   f32,
	}
	// The distances of the square of the half side `half` around `center`, in tile
	// units, on the plane.
	planar :: proc(flat: matrix[4, 4]f32, center: [2]f32, half, height: f32) -> [4]f32 {
		return sides(flat, {center.x, center.y, 0.0}, {half, half, height})
	}
	EXTENT :: f64(mln_style.EXTENT)
	projection := mln_engine.tile_projection_ubo(id, frame, mln_engine.TILE_TRANSFORM_NONE)
	flat := glam.mat4_from_cols_array(projection.fallback_matrix)
	height := mln_engine.frame_ground_height_limit(frame.ground) if frame.ground != nil else 0.0
	pad := reach * mln_engine.unwrapped_tile_id_pixels_to_tile_units(id, 1.0, f32(mln_engine.view_zoom(frame.view)))
	globe: Maybe(Globe)
	if mln_engine.view_is_globe(frame.view) {
		middle := EXTENT / 2.0 - linalg.array_cast(projection.translate, f64)
		globe = Globe {
			matrix_ = glam.mat4_from_cols_array(projection.matrix_),
			anchor  = mln_engine.vertical_perspective_projection_tile_coordinates_to_sphere(&middle, id),
			angle   = reach * mln_engine.globe_extrude_scale(frame.view, id),
		}
	}
	parts := mln_engine.tile_mask_parts(mask)
	bounds := make([dynamic][4]i16, 0, len(parts), context.temp_allocator)
	for part in parts {
		rect := part_rect(part) or_continue
		l, t, r, b := f32(rect[0]), f32(rect[1]), f32(rect[2]), f32(rect[3])
		center := [2]f32{support.midpoint(l, r), support.midpoint(t, b)}
		// Leave a tile unit for rounding at the cut and in the shader.
		half := support.max_num(r - l, b - t) * 0.5 + 1.0
		limits: [4]f32
		if sphere, is_globe := globe.?; is_globe {
			tile_point := linalg.array_cast(center, f64)
			on_sphere := mln_engine.vertical_perspective_projection_tile_coordinates_to_sphere(&tile_point, id)
			up := linalg.array_cast(on_sphere, f32)
			east := linalg.cross([3]f32{0.0, 1.0, 0.0}, up)
			cos_lat := linalg.length(east)
			east /= cos_lat
			north := linalg.cross(up, east)
			offset := linalg.array_cast(on_sphere - sphere.anchor, f32)
			local := glam.mat4_from_cols_array(
				[16]f32 {
					east.x,
					east.y,
					east.z,
					0.0,
					north.x,
					north.y,
					north.z,
					0.0,
					up.x,
					up.y,
					up.z,
					0.0,
					offset.x,
					offset.y,
					offset.z,
					1.0,
				},
			)
			// The tangent square scales by cos(latitude). Each second
			// partial of the unit sphere in Mercator radians has length
			// at most one, so the Taylor remainder is at most (2h)^2 / 2.
			h := half * math.TAU * projection.tile_mercator_coords[2]
			kernel := math.SQRT_TWO * sphere.angle
			elevation := height / f32(mln_engine.VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
			width := (h * cos_lat + 2.0 * h * h + kernel) * (1.0 + elevation)
			// At chord distance d from the center the surface drops by
			// d^2 / 2. The equatorial half diagonal bounds that distance.
			chord := math.SQRT_TWO * h + kernel
			depth := chord * chord * 0.5 + elevation
			limits = sides(glam.mat4_mul_mat4(sphere.matrix_, local), {}, {width, width, depth})
			// The shader blends clip positions. Both projections must
			// exclude the patch on the same side during the transition.
			if projection.projection_transition < 1.0 {
				limits = linalg.max(limits, planar(flat, center, half + pad, height))
			}
		} else {
			limits = planar(flat, center, half + pad, height)
		}
		outside := false
		for limit in limits {
			outside ||= limit < 0.0
		}
		if !outside {
			append(&bounds, rect)
		}
	}
	return bounds[:]
}

// The rows of the vertices or instances of a layout, in order. Clipped pieces read
// the original feature's paint. The GPU owns the indices, so the CPU keeps only the
// end of each feature's run.
@(private = "file")
Row_Iter :: struct {
	ends: []u32, // Borrowed: valid while the bucket is.
	row:  int,
	at:   u32,
}

@(private = "file", require_results)
row_iter_next :: proc(self: ^Row_Iter) -> (row: mln_engine.Feature_Row_Vertex, ok: bool) {
	for self.row < len(self.ends) && self.at >= self.ends[self.row] {
		self.row += 1
	}
	if self.row >= len(self.ends) {
		return {}, false
	}
	self.at += 1
	return {row = u32(self.row)}, true
}

// Appends the parts of the segment from `a` to `b` in `bounds`, which are disjoint.
// Most segments fit entirely in one of them, so it stops as soon as one keeps the
// whole segment.
@(private = "file")
clip_segment :: proc(lines: ^Shape_Bucket, a, b: [2]i16, bounds: [][4]i16) {
	segment := [2]mln_style.Geometry_Coordinate{a, b}
	low, high := linalg.min(a, b), linalg.max(a, b)
	for rect in bounds {
		left, top, right, bottom := rect[0], rect[1], rect[2], rect[3]
		if high.x < left || low.x >= right || high.y < top || low.y > bottom {
			continue
		}
		south_edge := bottom == i16(mln_style.EXTENT)
		clipped := clip_to_box(segment, left, top, right, bottom, south_edge) or_continue
		shape_bucket_segment(lines, clipped)
		if clipped == segment {
			break
		}
	}
}

// The intersection of a triangle with a box is convex. The internal
// edges of its triangle fan cancel in the density.
@(private = "file")
clip_triangle :: proc(fills, edges: ^Shape_Bucket, triangle: [3][2]i16, bounds: [4]i16) {
	l, t, r, b := bounds[0], bounds[1], bounds[2], bounds[3]
	p0, p1, p2 := triangle[0], triangle[1], triangle[2]
	if (p0.x <= l && p1.x <= l && p2.x <= l) ||
	   (p0.x >= r && p1.x >= r && p2.x >= r) ||
	   (p0.y <= t && p1.y <= t && p2.y <= t) ||
	   (p0.y >= b && p1.y >= b && p2.y >= b) {
		return
	}
	inside := true
	for p in triangle {
		inside &&= p.x >= l && p.x <= r && p.y >= t && p.y <= b
	}
	if inside {
		shape_bucket_triangle(fills, edges, {p0, p1, p2})
		return
	}
	outline := [?][2]f64{([2]f64)(p0), ([2]f64)(p1), ([2]f64)(p2), ([2]f64)(p0)}
	ring := mln_engine.clip_ring(outline[:], {f64(l), f64(t), f64(r), f64(b)})
	defer delete(ring, context.allocator)
	if len(ring) < 2 {
		return
	}
	to_point :: proc(p: [2]f64) -> mln_style.Geometry_Coordinate {
		return {support.saturating_cast(i16, support.round(p.x)), support.saturating_cast(i16, support.round(p.y))}
	}
	first := ring[0]
	tail := ring[1:len(ring) - 1]
	for i in 0 ..< len(tail) - 1 {
		shape_bucket_triangle(fills, edges, {to_point(first), to_point(tail[i]), to_point(tail[i + 1])})
	}
}

// The bucket of the parts of the tile in `bounds`, without paint: its
// vertices and instances have the rows of `self`'s. Returns memory from
// `allocator`; free it with `heatmap_bucket_destroy`.
@(private, require_results)
heatmap_bucket_masked :: proc(
	self: ^Heatmap_Bucket,
	bounds: [][4]i16,
	allocator := context.allocator,
) -> Heatmap_Bucket {
	context.allocator = allocator
	result := heatmap_bucket_default()
	if len(self.centers) != 0 {
		features := Row_Iter {
			ends = self.row_ends[:],
		}
		rows := mln_engine.geometry_list_values(&result.features)
		points := make([dynamic][2]i16)
		defer delete(points)
		centers: for center in self.centers {
			row, has_row := row_iter_next(&features)
			for rect in bounds {
				if center.x >= rect[0] && center.x < rect[2] && center.y >= rect[1] && center.y < rect[3] {
					if has_row {
						append(rows, row, row, row, row)
					}
					append(&points, center)
					continue centers
				}
			}
		}
		add_point_quads(
			mln_engine.geometry_list_values(&result.vertices),
			&result.segments,
			0.0,
			points[:],
			proc(a1: [2]i16) -> Heatmap_Layout_Vertex {return {a1 = a1}},
		)
	}
	for &shape in self.shapes {
		if shape.shape == .Boundary || shape.shape == .Fold {
			continue
		}
		features := Row_Iter {
			ends = shape.row_ends[:],
		}
		pieces := shape_bucket_make(shape.shape)
		edges := shape_bucket_make(.Boundary)
		for i in 0 ..< len(shape.positions) / 3 {
			a, b, c := shape.positions[i * 3], shape.positions[i * 3 + 1], shape.positions[i * 3 + 2]
			if shape.shape == .Line {
				clip_segment(&pieces, a, b, bounds)
			} else {
				for rect in bounds {
					clip_triangle(&pieces, &edges, {a, b, c}, rect)
				}
			}
			row := row_iter_next(&features) or_continue
			for group in ([2]^Shape_Bucket{&pieces, &edges}) {
				rows := mln_engine.geometry_list_values(&group.features)
				for len(rows) < mln_engine.geometry_list_len(&group.instances) {
					append(rows, row)
				}
			}
		}
		for group in ([2]^Shape_Bucket{&pieces, &edges}) {
			if mln_engine.geometry_list_is_empty(&group.instances) {
				shape_bucket_destroy(group)
			} else {
				append(&result.shapes, group^)
			}
		}
	}
	return result
}
