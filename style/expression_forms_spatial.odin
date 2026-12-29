package mln_style

import "core:math"
import "core:math/linalg"
import "mln:support"
import geojson "mln:third_party/geojson"

// Shared 2D bounding-box, segment, and polygon ray-casting helpers for the
// `distance` (`f64`) and `within` (`i64`, widened to `i128` for exact
// products) expression forms. The generic helpers call the `f64_*` and `i64_*` procs through the generated
// `scalar_*` groups.

// Whether a point on a polygon's boundary is within it.
@(private)
Boundary_Mode :: enum {
	Inside,
	Outside,
}

// The empty bounding box `[min_x, min_y, max_x, max_y]`.
@(private)
f64_empty_bbox :: proc($T: typeid) -> [4]f64 where T == f64 {
	return {math.INF_F64, math.INF_F64, math.NEG_INF_F64, math.NEG_INF_F64}
}

// Zero of the widened coordinate type.
// impl(Scalar)
@(private)
f64_wide_zero :: proc($T: typeid) -> f64 where T == f64 {
	return 0.0
}

// impl(Scalar)
@(private)
f64_min_coord :: proc(self, other: f64) -> f64 {
	return support.min_num(self, other)
}

// impl(Scalar)
@(private)
f64_max_coord :: proc(self, other: f64) -> f64 {
	return support.max_num(self, other)
}

// The widened coordinate, used for differences and cross products: the
// value itself.
// impl(Scalar)
@(private)
f64_widen :: proc(self: f64) -> f64 {
	return self
}

// Whether a ray from `p` toward `+x` crosses the edge from `p1` to `p2`,
// given that `p.y` lies strictly between `p1.y` and `p2.y` (inclusive on
// the lower endpoint).
// impl(Scalar, ray_crosses_edge)
@(private)
f64_ray_crosses_edge :: proc(p, p1, p2: [2]f64) -> bool {
	return p.x < (p2.x - p1.x) * (p.y - p1.y) / (p2.y - p1.y) + p1.x
}

// The empty bounding box `[min_x, min_y, max_x, max_y]`.
@(private)
i64_empty_bbox :: proc($T: typeid) -> [4]i64 where T == i64 {
	return {max(i64), max(i64), min(i64), min(i64)}
}

// Zero of the widened coordinate type, `i128`.
// impl(Scalar)
@(private)
i64_wide_zero :: proc($T: typeid) -> i128 where T == i64 {
	return 0
}

// impl(Scalar)
@(private)
i64_min_coord :: proc(self, other: i64) -> i64 {
	return min(self, other)
}

// impl(Scalar)
@(private)
i64_max_coord :: proc(self, other: i64) -> i64 {
	return max(self, other)
}

// The widened coordinate, `i128`, where differences and their products are
// exact.
// impl(Scalar)
@(private)
i64_widen :: proc(self: i64) -> i128 {
	return i128(self)
}

// Whether a ray from `p` toward `+x` crosses the edge from `p1` to `p2`,
// given that `p.y` lies strictly between `p1.y` and `p2.y` (inclusive on
// the lower endpoint).
// impl(Scalar, ray_crosses_edge)
@(private)
i64_ray_crosses_edge :: proc(p, p1, p2: [2]i64) -> bool {
	// Compare without division by multiplying both sides by the edge's
	// non-zero height in `i128` so tile-coordinate crossings stay exact.
	edge := delta(p1, p2)
	to_p := delta(p1, p)
	lhs, rhs := to_p.x * edge.y, edge.x * to_p.y
	return lhs < rhs if edge.y > 0 else lhs > rhs
}

// Expands `bbox` to include `p`.
@(private)
update_bbox :: proc(bbox: ^[4]$T, p: [2]T) {
	bbox[0] = scalar_min_coord(bbox[0], p.x)
	bbox[1] = scalar_min_coord(bbox[1], p.y)
	bbox[2] = scalar_max_coord(bbox[2], p.x)
	bbox[3] = scalar_max_coord(bbox[3], p.y)
}

// Returns whether `bbox1` lies strictly within `bbox2`.
@(private)
box_within_box :: proc(bbox1, bbox2: ^[4]$T) -> bool {
	return !(bbox1[0] <= bbox2[0] || bbox1[2] >= bbox2[2] || bbox1[1] <= bbox2[1] || bbox1[3] >= bbox2[3])
}

// `to - from`, widened for products.
@(private = "file")
delta :: proc(from, to: [2]$T) -> [2](i128 when T == i64 else f64) {
	return {scalar_widen(to.x) - scalar_widen(from.x), scalar_widen(to.y) - scalar_widen(from.y)}
}

// Whether a ray from `p` toward `+x` crosses the edge from `p1` to `p2`.
@(private)
ray_intersect :: proc(p, p1, p2: [2]$T) -> bool {
	return ((p1.y > p.y) != (p2.y > p.y)) && scalar_ray_crosses_edge(p, p1, p2)
}

// Returns whether `p` lies on the closed segment from `p1` to `p2`.
@(private)
point_on_boundary :: proc(p, p1, p2: [2]$T) -> bool {
	v1 := delta(p1, p)
	v2 := delta(p2, p)
	zero := scalar_wide_zero(T)
	return linalg.cross(v1, v2) == zero && v1.x * v2.x <= zero && v1.y * v2.y <= zero
}

// Returns whether the non-parallel segments `a -> b` and `c -> d` strictly
// cross each other.
@(private)
segment_intersect_segment :: proc(a, b, c_, d: [2]$T) -> bool {
	if linalg.cross(delta(c_, d), delta(a, b)) == scalar_wide_zero(T) {
		return false
	}

	two_sided :: proc(p1, p2, q1, q2: [2]T) -> bool {
		zero := scalar_wide_zero(T)
		q := delta(q1, q2)
		ret1 := linalg.cross(delta(q1, p1), q)
		ret2 := linalg.cross(delta(q1, p2), q)
		return (ret1 > zero && ret2 < zero) || (ret1 < zero && ret2 > zero)
	}

	return two_sided(a, b, c_, d) && two_sided(c_, d, a, b)
}

// Ray casting test for whether `point` lies in `polygon`. Rings with fewer
// than two points have no edges.
@(private)
point_within_polygon :: proc(point: [2]$T, polygon: [][dynamic][2]T, boundary_mode: Boundary_Mode) -> bool {
	within := false
	for ring in polygon {
		for i in 1 ..< len(ring) {
			if point_on_boundary(point, ring[i - 1], ring[i]) {
				return boundary_mode == .Inside
			}
			if ray_intersect(point, ring[i - 1], ring[i]) {
				within = !within
			}
		}
	}
	return within
}

// The geometry of each feature of `geojson_` that has one; a bare geometry
// is one. The pointers borrow from `geojson_`. Returns memory from
// `allocator`; free it with `delete`.
@(private)
geojson_geometries :: proc(geojson_: ^geojson.Geo_Json, allocator := context.allocator) -> []^geojson.Geometry {
	geometries := make([dynamic]^geojson.Geometry, allocator)
	switch &g in geojson_ {
	case geojson.Geometry:
		append(&geometries, &g)
	case geojson.Feature:
		if geometry_, ok := &g.geometry.?; ok {
			append(&geometries, geometry_)
		}
	case geojson.Feature_Collection:
		for &f in g.features {
			if geometry_, ok := &f.geometry.?; ok {
				append(&geometries, geometry_)
			}
		}
	}
	return geometries[:]
}
