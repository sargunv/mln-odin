package mln_engine

import "core:math/linalg"

// Whether points, lines and polygons in tile units meet. A list of rings or
// lines is what `rings` of `mln_style.Tile_Feature_Geometry_Collection` holds.
// Integer arithmetic is in `i64`, wide enough for any product of differences of
// `i16` coordinates.

@(private = "file")
Geometry_Coordinate :: [2]i16

@(require_results)
polygon_contains_point :: proc(ring: []Geometry_Coordinate, p: Geometry_Coordinate) -> bool {
	inside := false
	j := len(ring) - 1
	for p1, i in ring {
		p2 := ring[j]
		if ((p1.y > p.y) != (p2.y > p.y)) &&
		   (f32(p.x) <
				   f32(i32(p2.x) - i32(p1.x)) * f32(i32(p.y) - i32(p1.y)) / f32(i32(p2.y) - i32(p1.y)) + f32(p1.x)) {
			inside = !inside
		}
		j = i
	}
	return inside
}

// Code from <http://stackoverflow.com/a/1501725/331379>.
@(private = "file")
dist_to_segment_squared :: proc(p, v, w: Geometry_Coordinate) -> f32 {
	if v == w {
		return dist_sqr_i16(p, v)
	}
	l2 := dist_sqr_i16(v, w)
	dot := (i64(p.x) - i64(v.x)) * (i64(w.x) - i64(v.x)) + (i64(p.y) - i64(v.y)) * (i64(w.y) - i64(v.y))
	t := f32(dot) / l2
	if t < 0.0 {
		return dist_sqr_i16(p, v)
	}
	if t > 1.0 {
		return dist_sqr_i16(p, w)
	}
	d := ([2]f32)(w) - ([2]f32)(v)
	q := d * t + ([2]f32)(v)
	return dist_sqr_i16_f32(p, q)
}

@(private = "file")
point_intersects_buffered_line :: proc(p: Geometry_Coordinate, line: []Geometry_Coordinate, radius: f32) -> bool {
	radius_squared := radius * radius

	if len(line) == 1 {
		return dist_sqr_i16(p, line[0]) < radius_squared
	}
	if len(line) == 0 {
		return false
	}

	for i in 1 ..< len(line) {
		// Find line segments that have a distance <= radius^2 to p
		// In that case, we treat the line as "containing point p".
		v := line[i - 1]
		w := line[i]
		if dist_to_segment_squared(p, v, w) < radius_squared {
			return true
		}
	}
	return false
}

// http://bryceboe.com/2006/10/23/line-segment-intersection-algorithm/
@(private = "file")
is_counter_clockwise :: proc(a, b, c_: Geometry_Coordinate) -> bool {
	l := (i64(c_.y) - i64(a.y)) * (i64(b.x) - i64(a.x))
	r := (i64(b.y) - i64(a.y)) * (i64(c_.x) - i64(a.x))
	return l > r
}

@(private = "file")
line_segment_intersects_line_segment :: proc(a0, a1, b0, b1: Geometry_Coordinate) -> bool {
	return(
		is_counter_clockwise(a0, b0, b1) != is_counter_clockwise(a1, b0, b1) &&
		is_counter_clockwise(a0, a1, b0) != is_counter_clockwise(a0, a1, b1) \
	)
}

@(private = "file")
line_intersects_line :: proc(line_a, line_b: []Geometry_Coordinate) -> bool {
	if len(line_a) == 0 || len(line_b) == 0 {
		return false
	}
	for i in 0 ..< len(line_a) - 1 {
		a0 := line_a[i]
		a1 := line_a[i + 1]
		for j in 0 ..< len(line_b) - 1 {
			b0 := line_b[j]
			b1 := line_b[j + 1]
			if line_segment_intersects_line_segment(a0, a1, b0, b1) {
				return true
			}
		}
	}
	return false
}

@(private = "file")
line_intersects_buffered_line :: proc(line_a, line_b: []Geometry_Coordinate, radius: f32) -> bool {
	if len(line_a) > 1 {
		if line_intersects_line(line_a, line_b) {
			return true
		}

		// Check whether any point in either line is within radius of the other line
		for p in line_b {
			if point_intersects_buffered_line(p, line_a, radius) {
				return true
			}
		}
	}

	for p in line_a {
		if point_intersects_buffered_line(p, line_b, radius) {
			return true
		}
	}

	return false
}

@(require_results)
polygon_intersects_buffered_point :: proc(
	polygon: []Geometry_Coordinate,
	point: Geometry_Coordinate,
	radius: f32,
) -> bool {
	return polygon_contains_point(polygon, point) || point_intersects_buffered_line(point, polygon, radius)
}

@(require_results)
polygon_intersects_buffered_line :: proc(polygon, line: []Geometry_Coordinate, radius: f32) -> bool {
	if len(polygon) >= 3 {
		for p in line {
			if polygon_contains_point(polygon, p) {
				return true
			}
		}
	}

	return line_intersects_buffered_line(polygon, line, radius)
}

@(require_results)
polygon_intersects_buffered_multi_line :: proc(
	polygon: []Geometry_Coordinate,
	multi_line: [][dynamic]Geometry_Coordinate,
	radius: f32,
) -> bool {
	for line in multi_line {
		if polygon_intersects_buffered_line(polygon, line[:], radius) {
			return true
		}
	}
	return false
}

@(private, require_results)
polygon_intersects_polygon :: proc(polygon_a, polygon_b: []Geometry_Coordinate) -> bool {
	for p in polygon_a {
		if polygon_contains_point(polygon_b, p) {
			return true
		}
	}

	for p in polygon_b {
		if polygon_contains_point(polygon_a, p) {
			return true
		}
	}

	return line_intersects_line(polygon_a, polygon_b)
}

@(require_results)
polygon_intersects_multi_polygon :: proc(
	polygon: []Geometry_Coordinate,
	multi_polygon: [][dynamic]Geometry_Coordinate,
) -> bool {
	for ring in multi_polygon {
		if polygon_intersects_polygon(polygon, ring[:]) {
			return true
		}
	}

	return false
}

// Whether the polygon or point `a` and the polygon `b`, rings in
// unrounded units, meet: one has a corner inside the other, or their edges
// cross, the closing edges included.
@(require_results)
polygons_intersect :: proc(a, b: [][2]f32) -> bool {
	for p in a {
		if ring_contains(b, p) {
			return true
		}
	}
	for p in b {
		if ring_contains(a, p) {
			return true
		}
	}
	return rings_cross(a, b)
}

// The iterator that `edges` returns.
@(private = "file")
Edges_Iter :: struct {
	ring:  [][2]f32, // Borrowed: valid until the caller's ring changes.
	index: int, // The corner that the next edge starts at.
}

// The edges of `ring`, closed.
@(private = "file")
edges :: proc(ring: [][2]f32) -> Edges_Iter {
	return {ring = ring}
}

// The next edge, from `a` to `b`. A ring of one corner has one edge, from the
// corner to itself.
@(private = "file")
edges_next :: proc(it: ^Edges_Iter) -> (a, b: [2]f32, ok: bool) {
	if it.index >= len(it.ring) {
		return {}, {}, false
	}
	a = it.ring[it.index]
	it.index += 1
	b = it.ring[it.index if it.index < len(it.ring) else 0]
	return a, b, true
}

// Whether `p` is inside `ring`, in unrounded units, by the crossings of a
// ray from it.
@(require_results)
ring_contains :: proc(ring: [][2]f32, p: [2]f32) -> bool {
	count := 0
	it := edges(ring)
	for a, b in edges_next(&it) {
		if (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
			count += 1
		}
	}
	return count % 2 == 1
}

// Whether an edge of the ring `a` crosses one of the ring `b`, the closing
// edges included.
@(require_results)
rings_cross :: proc(a, b: [][2]f32) -> bool {
	// Whether the segments `a0`-`a1` and `b0`-`b1` cross.
	segments_cross :: proc(a0, a1, b0, b1: [2]f32) -> bool {
		turn :: proc(a, b, c_: [2]f32) -> bool {
			return linalg.cross(b - a, c_ - a) > 0.0
		}
		return turn(a0, b0, b1) != turn(a1, b0, b1) && turn(a0, a1, b0) != turn(a0, a1, b1)
	}
	edges_a := edges(a)
	for a0, a1 in edges_next(&edges_a) {
		edges_b := edges(b)
		for b0, b1 in edges_next(&edges_b) {
			if segments_cross(a0, a1, b0, b1) {
				return true
			}
		}
	}
	return false
}
