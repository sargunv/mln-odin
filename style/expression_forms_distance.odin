package mln_style

import "base:runtime"
import "core:container/priority_queue"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "mln:support"
import cheap_ruler "mln:third_party/cheap_ruler"
import geo_types "mln:third_party/geo_types"
import geojson "mln:third_party/geojson"
import serde_json "mln:third_party/serde_json"
import mln_wire "mln:wire"

// Distances are in meters, measured with a cheap ruler at the latitude of
// the feature's first point.

// The algorithms work on `geometry`'s points, in the shapes below: a polygon
// is its rings, the exterior first. `geometry_from_geo` converts to them.
@(private)
Line_String :: [dynamic][2]f64
@(private)
Multi_Point :: [dynamic][2]f64
@(private)
Multi_Line_String :: [dynamic]Line_String
@(private)
Polygon :: [dynamic]Line_String

// Returns memory from `allocator`; free it with `lines_destroy`.
@(private = "file")
lines_clone :: proc(lines: []Line_String, allocator: runtime.Allocator) -> [dynamic]Line_String {
	result := make([dynamic]Line_String, 0, len(lines), allocator)
	for line in lines {
		append(&result, slice.clone_to_dynamic(line[:], allocator))
	}
	return result
}

@(private = "file")
lines_destroy :: proc(lines: [dynamic]Line_String) {
	for line in lines {
		delete(line)
	}
	delete(lines)
}

@(private = "file")
lines_equal :: proc(a, b: []Line_String) -> bool {
	if len(a) != len(b) {
		return false
	}
	for line, i in a {
		slice.equal(line[:], b[i][:]) or_return
	}
	return true
}

// A polygon's rings and their bounding box.
//
// Free it with `bounded_polygon_destroy`.
@(private)
Bounded_Polygon :: struct {
	rings: Polygon, // Owned.
	bbox:  [4]f64,
}

// Takes ownership of `rings`.
@(private)
bounded_polygon_make :: proc(rings: Polygon) -> Bounded_Polygon {
	bbox := polygon_bbox(rings[:])
	return Bounded_Polygon{rings = rings, bbox = bbox}
}

// Returns memory from `allocator`; free it with `bounded_polygon_destroy`.
@(private)
bounded_polygon_clone :: proc(p: ^Bounded_Polygon, allocator := context.allocator) -> Bounded_Polygon {
	return Bounded_Polygon{rings = lines_clone(p.rings[:], allocator), bbox = p.bbox}
}

// Frees each ring with the allocator it was made with.
@(private)
bounded_polygon_destroy :: proc(p: ^Bounded_Polygon) {
	lines_destroy(p.rings)
	p^ = {}
}

@(private)
bounded_polygon_equal :: proc(a, b: ^Bounded_Polygon) -> bool {
	return lines_equal(a.rings[:], b.rings[:]) && a.bbox == b.bbox
}

// A geometry in the shapes the algorithms work on.
//
// It owns its arrays; free it with `geometry_destroy`.
@(private)
Geometry :: union #no_nil {
	[2]f64,
	Geometry_Multi_Point,
	Geometry_Line_String,
	Multi_Line_String,
	Bounded_Polygon,
	[dynamic]Bounded_Polygon,
	Geometry_Collection,
}

// Distinct, as a `Geometry` tells it from a line, which has the same shape.
@(private)
Geometry_Multi_Point :: distinct Multi_Point

// Distinct, as a `Geometry` tells it from a set of points, which has the same
// shape.
@(private)
Geometry_Line_String :: distinct Line_String

// A geometry collection, which has no distance.
@(private)
Geometry_Collection :: struct {}

// Returns memory from `allocator`; free it with `geometry_destroy`.
@(private)
geometry_clone :: proc(g: ^Geometry, allocator := context.allocator) -> Geometry {
	switch &x in g {
	case [2]f64:
		return x
	case Geometry_Multi_Point:
		return Geometry_Multi_Point(slice.clone_to_dynamic(x[:], allocator))
	case Geometry_Line_String:
		return Geometry_Line_String(slice.clone_to_dynamic(x[:], allocator))
	case Multi_Line_String:
		return lines_clone(x[:], allocator)
	case Bounded_Polygon:
		return bounded_polygon_clone(&x, allocator)
	case [dynamic]Bounded_Polygon:
		polygons := make([dynamic]Bounded_Polygon, 0, len(x), allocator)
		for &polygon in x {
			append(&polygons, bounded_polygon_clone(&polygon, allocator))
		}
		return polygons
	case Geometry_Collection:
		return x
	}
	return {}
}

// Frees each array with the allocator it was made with.
@(private)
geometry_destroy :: proc(g: ^Geometry) {
	switch &x in g {
	case [2]f64:
	case Geometry_Multi_Point:
		delete(x)
	case Geometry_Line_String:
		delete(x)
	case Multi_Line_String:
		lines_destroy(x)
	case Bounded_Polygon:
		bounded_polygon_destroy(&x)
	case [dynamic]Bounded_Polygon:
		support.destroy_list(&x, bounded_polygon_destroy)
	case Geometry_Collection:
	}
	g^ = {}
}

@(private)
geometry_equal :: proc(a, b: ^Geometry) -> bool {
	switch &x in a {
	case [2]f64:
		y, ok := b.([2]f64)
		return ok && x == y
	case Geometry_Multi_Point:
		y, ok := b.(Geometry_Multi_Point)
		return ok && slice.equal(x[:], y[:])
	case Geometry_Line_String:
		y, ok := b.(Geometry_Line_String)
		return ok && slice.equal(x[:], y[:])
	case Multi_Line_String:
		y, ok := b.(Multi_Line_String)
		return ok && lines_equal(x[:], y[:])
	case Bounded_Polygon:
		y, ok := &b.(Bounded_Polygon)
		return ok && bounded_polygon_equal(&x, y)
	case [dynamic]Bounded_Polygon:
		y, ok := b.([dynamic]Bounded_Polygon)
		if !ok || len(x) != len(y) {
			return false
		}
		for &polygon, i in x {
			bounded_polygon_equal(&polygon, &y[i]) or_return
		}
		return true
	case Geometry_Collection:
		_, ok := b.(Geometry_Collection)
		return ok
	}
	return false
}

// `geometry` in the shapes the algorithms work on: a line its two points, a
// rectangle or a triangle its polygon. Returns memory from `allocator`;
// free it with `geometry_destroy`.
@(private = "file")
geometry_from_geo :: proc(geometry: ^geo_types.Geometry(f64), allocator := context.allocator) -> Geometry {
	line :: proc(l: ^geo_types.Line_String(f64), allocator: runtime.Allocator) -> Line_String {
		return slice.clone_to_dynamic(l.coords[:], allocator)
	}
	polygon :: proc(p: ^geo_types.Polygon(f64), allocator: runtime.Allocator) -> Bounded_Polygon {
		exterior := &p.exterior
		interiors := p.interiors[:]
		rings := make(Polygon, 0, 1 + len(interiors), allocator)
		// A polygon of no rings has an empty exterior.
		if len(exterior.coords) != 0 || len(interiors) != 0 {
			append(&rings, line(exterior, allocator))
		}
		for &interior in interiors {
			append(&rings, line(&interior, allocator))
		}
		return bounded_polygon_make(rings)
	}
	switch &g in geometry {
	case geo_types.Point(f64):
		return g.coord
	case geo_types.Multi_Point(f64):
		points := make(Geometry_Multi_Point, 0, len(g.points), allocator)
		for p in g.points {
			append(&points, p.coord)
		}
		return points
	case geo_types.Line(f64):
		return Geometry_Line_String(slice.clone_to_dynamic([][2]f64{g.start, g.end}, allocator))
	case geo_types.Line_String(f64):
		return Geometry_Line_String(line(&g, allocator))
	case geo_types.Multi_Line_String(f64):
		lines := make(Multi_Line_String, 0, len(g.lines), allocator)
		for &l in g.lines {
			append(&lines, line(&l, allocator))
		}
		return lines
	case geo_types.Polygon(f64):
		return polygon(&g, allocator)
	case geo_types.Multi_Polygon(f64):
		polygons := make([dynamic]Bounded_Polygon, 0, len(g.polygons), allocator)
		for &p in g.polygons {
			append(&polygons, polygon(&p, allocator))
		}
		return polygons
	case geo_types.Rect(f64):
		p := geo_types.rect_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&p)
		return polygon(&p, allocator)
	case geo_types.Triangle(f64):
		p := geo_types.triangle_to_polygon(g, allocator)
		defer geo_types.polygon_destroy(&p)
		return polygon(&p, allocator)
	case geo_types.Geometry_Collection(f64):
		return Geometry_Collection{}
	}
	return {}
}

@(private = "file")
MIN_POINTS_SIZE :: 100
@(private = "file")
MIN_LINE_POINTS_SIZE :: 50
@(private)
INFINITE_DISTANCE :: math.INF_F64

// Inclusive index range for a multipoint or linestring container.
@(private)
Index_Range :: struct {
	start: int,
	end:   int,
}

@(private = "file")
range_size :: proc(range: Index_Range) -> int {
	return range.end - range.start + 1
}

@(private = "file")
is_range_safe :: proc(range: Index_Range, threshold: int) -> bool {
	ret := range.end >= range.start && range.end < threshold
	if !ret {
		support.log_event(.Error, LOG_TARGET_STYLE, "Index is out of range")
	}
	return ret
}

// The halves of `range`, either of which may be absent.
@(private = "file")
split_range :: proc(range: Index_Range, is_line: bool) -> (first: Maybe(Index_Range), second: Maybe(Index_Range)) {
	if range.start > range.end {
		return nil, nil
	}
	size := range_size(range)
	if is_line {
		if size == 2 {
			return range, nil
		}
		size1 := size / 2
		return Index_Range{range.start, range.start + size1}, Index_Range{range.start + size1, range.end}
	}
	if size == 1 {
		return range, nil
	}
	size1 := size / 2 - 1
	return Index_Range{range.start, range.start + size1}, Index_Range{range.start + size1 + 1, range.end}
}

// The bounding box of `points[range]` (a multipoint or a linestring).
@(private)
range_bbox :: proc(points: [][2]f64, range: Index_Range) -> [4]f64 {
	if !is_range_safe(range, len(points)) {
		return f64_empty_bbox(f64)
	}

	bbox := f64_empty_bbox(f64)
	for p in points[range.start:range.end + 1] {
		update_bbox(&bbox, p)
	}
	return bbox
}

@(private = "file")
polygon_bbox :: proc(polygon: []Line_String) -> [4]f64 {
	bbox := f64_empty_bbox(f64)
	for ring in polygon {
		for p in ring {
			update_bbox(&bbox, p)
		}
	}
	return bbox
}

@(private = "file")
is_multi_point_valid :: proc(points: [][2]f64) -> bool {
	if len(points) == 0 {
		support.log_event(.Error, LOG_TARGET_STYLE, "Invalid MultiPoint with empty geometry points")
		return false
	}
	return true
}

@(private = "file")
is_line_string_valid :: proc(line: [][2]f64) -> bool {
	if len(line) < 2 {
		support.log_event(.Error, LOG_TARGET_STYLE, "Invalid LineString with fewer than 2 geometry points")
		return false
	}
	return true
}

@(private = "file")
is_polygon_valid :: proc(polygon: []Line_String) -> bool {
	if len(polygon) == 0 {
		support.log_event(.Error, LOG_TARGET_STYLE, "Invalid Polygon with empty rings")
		return false
	}
	for ring in polygon {
		if len(ring) < 3 {
			support.log_event(
				.Error,
				LOG_TARGET_STYLE,
				"Invalid Polygon with ring having fewer than 3 geometry points",
			)
			return false
		}
	}
	return true
}

// The distance between two bounding boxes: the ruler's distance from `{0, 0}`
// to `{dx, dy}`, the gaps between them on each axis. Zero when they overlap.
// `ok` is false when either box is empty.
@(private)
bbox_to_bbox_distance :: proc(bbox1, bbox2: ^[4]f64, ruler: ^cheap_ruler.Cheap_Ruler) -> (dist: f64, ok: bool) {
	if bbox1^ == f64_empty_bbox(f64) || bbox2^ == f64_empty_bbox(f64) {
		return 0, false
	}
	dx, dy: f64
	// bbox1 in left side
	if bbox1[2] < bbox2[0] {
		dx = bbox2[0] - bbox1[2]
	}
	// bbox1 in right side
	if bbox1[0] > bbox2[2] {
		dx = bbox1[0] - bbox2[2]
	}
	// bbox1 in above side
	if bbox1[1] > bbox2[3] {
		dy = bbox1[1] - bbox2[3]
	}
	// bbox1 in down side
	if bbox1[3] < bbox2[1] {
		dy = bbox2[1] - bbox1[3]
	}
	return cheap_ruler.cheap_ruler_distance(ruler, {0.0, 0.0}, {dx, dy}), true
}

// The distance from `point` to the nearest point of `line`, which has at
// least two points.
@(private)
point_to_line_distance :: proc(point: [2]f64, line: [][2]f64, ruler: ^cheap_ruler.Cheap_Ruler) -> f64 {
	// The minimum of the distances to the segments, without building a
	// `geo_types` line.
	dist := INFINITE_DISTANCE
	for i in 1 ..< len(line) {
		start, end := line[i - 1], line[i]
		dist = support.min_num(dist, cheap_ruler.cheap_ruler_point_to_segment_distance(ruler, point, start, end))
	}
	return dist
}

// Precondition: the two segments don't intersect.
@(private = "file")
segment_to_segment_distance :: proc(p1, p2, q1, q2: [2]f64, ruler: ^cheap_ruler.Cheap_Ruler) -> f64 {
	q := [2][2]f64{q1, q2}
	p := [2][2]f64{p1, p2}
	dist1 := support.min_num(point_to_line_distance(p1, q[:], ruler), point_to_line_distance(p2, q[:], ruler))
	dist2 := support.min_num(point_to_line_distance(q1, p[:], ruler), point_to_line_distance(q2, p[:], ruler))
	return support.min_num(dist1, dist2)
}

// `ok` is false for a range outside its line.
@(private)
line_to_line_range_distance :: proc(
	line1: [][2]f64,
	range1: Index_Range,
	line2: [][2]f64,
	range2: Index_Range,
	ruler: ^cheap_ruler.Cheap_Ruler,
) -> (
	dist: f64,
	ok: bool,
) {
	if !is_range_safe(range1, len(line1)) || !is_range_safe(range2, len(line2)) {
		return 0, false
	}

	dist = INFINITE_DISTANCE
	ps := line1[range1.start:range1.end + 1]
	qs := line2[range2.start:range2.end + 1]
	for i in 1 ..< len(ps) {
		for j in 1 ..< len(qs) {
			if segment_intersect_segment(ps[i - 1], ps[i], qs[j - 1], qs[j]) {
				return 0.0, true
			}
			dist = support.min_num(dist, segment_to_segment_distance(ps[i - 1], ps[i], qs[j - 1], qs[j], ruler))
		}
	}
	return dist, true
}

// `ok` is false for a range outside its point set.
@(private)
points_to_points_range_distance :: proc(
	points1: [][2]f64,
	range1: Index_Range,
	points2: [][2]f64,
	range2: Index_Range,
	ruler: ^cheap_ruler.Cheap_Ruler,
) -> (
	dist: f64,
	ok: bool,
) {
	if !is_range_safe(range1, len(points1)) || !is_range_safe(range2, len(points2)) {
		return 0, false
	}

	dist = INFINITE_DISTANCE
	for p in points1[range1.start:range1.end + 1] {
		for q in points2[range2.start:range2.end + 1] {
			dist = support.min_num(dist, cheap_ruler.cheap_ruler_distance(ruler, p, q))
			if dist == 0.0 {
				return dist, true
			}
		}
	}
	return dist, true
}

@(private)
point_to_polygon_distance :: proc(point: [2]f64, polygon: []Line_String, ruler: ^cheap_ruler.Cheap_Ruler) -> f64 {
	if point_within_polygon(point, polygon, .Inside) {
		return 0.0
	}
	dist := INFINITE_DISTANCE
	for ring in polygon {
		if len(ring) > 0 {
			front, back := ring[0], ring[len(ring) - 1]
			if front != back {
				closing := [2][2]f64{back, front}
				dist = support.min_num(dist, point_to_line_distance(point, closing[:], ruler))
				if dist == 0.0 {
					return dist
				}
			}
		}
		dist = support.min_num(dist, point_to_line_distance(point, ring[:], ruler))
		if dist == 0.0 {
			return dist
		}
	}
	return dist
}

// The edges of `ring`, closing it: (last, first), then (i - 1, i).
@(private = "file")
ring_edges :: proc(ring: [][2]f64) -> Ring_Edges_Iter {
	return Ring_Edges_Iter{ring = ring}
}

// The cursor of `ring_edges`: `index` is the index of the edge's second
// point; the first edge's first point is the ring's last.
@(private = "file")
Ring_Edges_Iter :: struct {
	ring:  [][2]f64, // Borrowed: valid until the iteration ends.
	index: int,
}

// The next edge, as its two points.
@(private = "file")
ring_edges_next :: proc(it: ^Ring_Edges_Iter) -> (p1: [2]f64, p2: [2]f64, ok: bool) {
	if it.index >= len(it.ring) {
		return
	}
	p1 = it.ring[it.index - 1 if it.index > 0 else len(it.ring) - 1]
	p2 = it.ring[it.index]
	it.index += 1
	return p1, p2, true
}

// `ok` is false for a range outside its line.
@(private)
line_to_polygon_range_distance :: proc(
	line: [][2]f64,
	range: Index_Range,
	polygon: []Line_String,
	ruler: ^cheap_ruler.Cheap_Ruler,
) -> (
	dist: f64,
	ok: bool,
) {
	if !is_range_safe(range, len(line)) {
		return 0, false
	}
	points := line[range.start:range.end + 1]

	for p in points {
		if point_within_polygon(p, polygon, .Inside) {
			return 0.0, true
		}
	}

	dist = INFINITE_DISTANCE
	for i in 1 ..< len(points) {
		for ring in polygon {
			edges := ring_edges(ring[:])
			for q1, q2 in ring_edges_next(&edges) {
				if segment_intersect_segment(points[i - 1], points[i], q1, q2) {
					return 0.0, true
				}
				dist = support.min_num(dist, segment_to_segment_distance(points[i - 1], points[i], q1, q2, ruler))
			}
		}
	}
	return dist, true
}

@(private = "file")
polygon_to_polygon_distance :: proc(
	polygon1, polygon2: ^Bounded_Polygon,
	ruler: ^cheap_ruler.Cheap_Ruler,
	current_mini_dist: f64,
) -> (
	dist: f64,
	ok: bool,
) {
	bbox_dist := bbox_to_bbox_distance(&polygon1.bbox, &polygon2.bbox, ruler) or_return
	if current_mini_dist != INFINITE_DISTANCE && bbox_dist >= current_mini_dist {
		return current_mini_dist, true
	}
	if bbox_dist == 0.0 {
		polygon_intersect :: proc(poly1, poly2: []Line_String) -> bool {
			for ring in poly1 {
				for p in ring {
					if point_within_polygon(p, poly2, .Inside) {
						return true
					}
				}
			}
			return false
		}
		if box_within_box(&polygon1.bbox, &polygon2.bbox) {
			if polygon_intersect(polygon1.rings[:], polygon2.rings[:]) {
				return 0.0, true
			}
		} else if polygon_intersect(polygon2.rings[:], polygon1.rings[:]) {
			return 0.0, true
		}
	}

	dist = current_mini_dist
	for ring1 in polygon1.rings {
		edges1 := ring_edges(ring1[:])
		for p1, p2 in ring_edges_next(&edges1) {
			for ring2 in polygon2.rings {
				edges2 := ring_edges(ring2[:])
				for q1, q2 in ring_edges_next(&edges2) {
					if bbox_dist == 0.0 && segment_intersect_segment(p1, p2, q1, q2) {
						return 0.0, true
					}
					dist = support.min_num(dist, segment_to_segment_distance(p1, p2, q1, q2, ruler))
				}
			}
		}
	}
	return dist, true
}

// A distance and the two index ranges it was measured between, ordered by the
// distance alone.
@(private = "file")
Dist_Pair :: struct {
	distance: f64,
	range_a:  Index_Range,
	range_b:  Index_Range,
}

// The candidate range pairs, the one with the biggest distance on top.
// Returns memory from `allocator`; free it with `priority_queue.destroy`.
@(private = "file")
dist_queue :: proc(allocator := context.allocator) -> priority_queue.Priority_Queue(Dist_Pair) {
	queue: priority_queue.Priority_Queue(Dist_Pair)
	_ = priority_queue.init(
		&queue,
		proc(a, b: Dist_Pair) -> bool {return support.total_cmp(a.distance, b.distance) == .Greater},
		priority_queue.default_swap_proc(Dist_Pair),
		allocator = allocator,
	)
	return queue
}

// Divide and conquer: O(n log n), against O(n²) by brute force. The ranges
// index into the geometries rather than copying them.

// Precondition: `points` and `polygon` are valid.
@(private)
points_to_polygon_distance :: proc(
	points: [][2]f64,
	polygon: ^Bounded_Polygon,
	ruler: ^cheap_ruler.Cheap_Ruler,
	current_mini_dist: f64,
) -> (
	dist: f64,
	ok: bool,
) {
	mini_dist := support.min_num(
		cheap_ruler.cheap_ruler_distance(ruler, points[0], polygon.rings[0][0]),
		current_mini_dist,
	)
	if mini_dist == 0.0 {
		return mini_dist, true
	}

	queue := dist_queue()
	defer priority_queue.destroy(&queue)
	priority_queue.push(&queue, Dist_Pair{0.0, {0, len(points) - 1}, {0, 0}})

	poly_bbox := polygon.bbox
	for pair in priority_queue.pop_safe(&queue) {
		range := pair.range_a
		if pair.distance >= mini_dist {
			continue
		}

		// In case the set size are relatively small, we could use
		// brute-force directly
		if range_size(range) <= MIN_LINE_POINTS_SIZE {
			if !is_range_safe(range, len(points)) {
				support.log_event(.Error, LOG_TARGET_STYLE, "Index is out of range")
				return 0, false
			}
			for p in points[range.start:range.end + 1] {
				temp_dist := point_to_polygon_distance(p, polygon.rings[:], ruler)
				mini_dist = support.min_num(mini_dist, temp_dist)
				if mini_dist == 0.0 {
					return 0.0, true
				}
			}
		} else {
			first, second := split_range(range, false)
			for half in ([2]Maybe(Index_Range){first, second}) {
				range_a := half.? or_continue
				range_a_bbox := range_bbox(points, range_a)
				temp_dist := bbox_to_bbox_distance(&range_a_bbox, &poly_bbox, ruler) or_return
				// Insert new pair to the queue if the bbox distance is less
				// than miniDist, The pair with biggest distance will be at
				// the top
				if temp_dist < mini_dist {
					priority_queue.push(&queue, Dist_Pair{temp_dist, range_a, {0, 0}})
				}
			}
		}
	}
	return mini_dist, true
}

// Precondition: `line` and `polygon` are valid.
@(private)
line_to_polygon_distance :: proc(
	line: [][2]f64,
	polygon: ^Bounded_Polygon,
	ruler: ^cheap_ruler.Cheap_Ruler,
	current_mini_dist: f64,
) -> (
	dist: f64,
	ok: bool,
) {
	mini_dist := support.min_num(
		cheap_ruler.cheap_ruler_distance(ruler, line[0], polygon.rings[0][0]),
		current_mini_dist,
	)
	if mini_dist == 0.0 {
		return mini_dist, true
	}

	queue := dist_queue()
	defer priority_queue.destroy(&queue)
	priority_queue.push(&queue, Dist_Pair{0.0, {0, len(line) - 1}, {0, 0}})

	poly_bbox := polygon.bbox
	for pair in priority_queue.pop_safe(&queue) {
		range := pair.range_a
		if pair.distance >= mini_dist {
			continue
		}

		// In case the set size are relatively small, we could use
		// brute-force directly
		if range_size(range) <= MIN_LINE_POINTS_SIZE {
			temp_dist := line_to_polygon_range_distance(line, range, polygon.rings[:], ruler) or_return
			if temp_dist == 0.0 {
				return temp_dist, true
			}
			mini_dist = support.min_num(mini_dist, temp_dist)
		} else {
			first, second := split_range(range, true)
			for half in ([2]Maybe(Index_Range){first, second}) {
				range_a := half.? or_continue
				range_a_bbox := range_bbox(line, range_a)
				temp_dist := bbox_to_bbox_distance(&range_a_bbox, &poly_bbox, ruler) or_return
				if temp_dist < mini_dist {
					priority_queue.push(&queue, Dist_Pair{temp_dist, range_a, {0, 0}})
				}
			}
		}
	}
	return mini_dist, true
}

// The four pairs of the halves of two split ranges (each the two results
// of `split_range`).
@(private = "file")
split_pairs :: proc(a, b: [2]Maybe(Index_Range)) -> Split_Pairs_Iter {
	return Split_Pairs_Iter{a = a, b = b}
}

// The cursor of `split_pairs`: `(a[0], b[0])`, `(a[0], b[1])`,
// `(a[1], b[0])`, `(a[1], b[1])`, skipping the pairs with an absent half.
@(private = "file")
Split_Pairs_Iter :: struct {
	a:     [2]Maybe(Index_Range),
	b:     [2]Maybe(Index_Range),
	index: int,
}

@(private = "file")
split_pairs_next :: proc(it: ^Split_Pairs_Iter) -> (range1: Index_Range, range2: Index_Range, ok: bool) {
	for it.index < 4 {
		index := it.index
		it.index += 1
		range1 = it.a[index / 2].? or_continue
		range2 = it.b[index % 2].? or_continue
		return range1, range2, true
	}
	return {}, {}, false
}

// Precondition: both lines are valid.
@(private)
line_to_line_distance :: proc(
	line1, line2: [][2]f64,
	ruler: ^cheap_ruler.Cheap_Ruler,
	current_mini_dist: f64,
) -> (
	dist: f64,
	ok: bool,
) {
	mini_dist := support.min_num(cheap_ruler.cheap_ruler_distance(ruler, line1[0], line2[0]), current_mini_dist)
	if mini_dist == 0.0 {
		return mini_dist, true
	}

	queue := dist_queue()
	defer priority_queue.destroy(&queue)
	priority_queue.push(&queue, Dist_Pair{0.0, {0, len(line1) - 1}, {0, len(line2) - 1}})

	for pair in priority_queue.pop_safe(&queue) {
		range_a, range_b := pair.range_a, pair.range_b
		if pair.distance >= mini_dist {
			continue
		}

		// In case the set size are relatively small, we could use
		// brute-force directly
		if range_size(range_a) <= MIN_LINE_POINTS_SIZE && range_size(range_b) <= MIN_LINE_POINTS_SIZE {
			temp_dist := line_to_line_range_distance(line1, range_a, line2, range_b, ruler) or_return
			if temp_dist == 0.0 {
				return temp_dist, true
			}
			mini_dist = support.min_num(mini_dist, temp_dist)
		} else {
			a0, a1 := split_range(range_a, true)
			b0, b1 := split_range(range_b, true)
			pairs := split_pairs({a0, a1}, {b0, b1})
			for range1, range2 in split_pairs_next(&pairs) {
				bbox1, bbox2 := range_bbox(line1, range1), range_bbox(line2, range2)
				temp_dist := bbox_to_bbox_distance(&bbox1, &bbox2, ruler) or_return
				if temp_dist < mini_dist {
					priority_queue.push(&queue, Dist_Pair{temp_dist, range1, range2})
				}
			}
		}
	}
	return mini_dist, true
}

// Precondition: both point sets are valid.
@(private)
points_to_points_distance :: proc(
	point_set1, point_set2: [][2]f64,
	ruler: ^cheap_ruler.Cheap_Ruler,
) -> (
	dist: f64,
	ok: bool,
) {
	mini_dist := cheap_ruler.cheap_ruler_distance(ruler, point_set1[0], point_set2[0])
	if mini_dist == 0.0 {
		return mini_dist, true
	}

	queue := dist_queue()
	defer priority_queue.destroy(&queue)
	priority_queue.push(&queue, Dist_Pair{0.0, {0, len(point_set1) - 1}, {0, len(point_set2) - 1}})

	for pair in priority_queue.pop_safe(&queue) {
		range_a, range_b := pair.range_a, pair.range_b
		if pair.distance >= mini_dist {
			continue
		}

		// In case the set size are relatively small, we could use
		// brute-force directly
		if range_size(range_a) <= MIN_POINTS_SIZE && range_size(range_b) <= MIN_POINTS_SIZE {
			temp_dist := points_to_points_range_distance(point_set1, range_a, point_set2, range_b, ruler) or_return
			if temp_dist == 0.0 {
				return temp_dist, true
			}
			mini_dist = support.min_num(mini_dist, temp_dist)
		} else {
			a0, a1 := split_range(range_a, false)
			b0, b1 := split_range(range_b, false)
			pairs := split_pairs({a0, a1}, {b0, b1})
			for range1, range2 in split_pairs_next(&pairs) {
				bbox1, bbox2 := range_bbox(point_set1, range1), range_bbox(point_set2, range2)
				temp_dist := bbox_to_bbox_distance(&bbox1, &bbox2, ruler) or_return
				if temp_dist < mini_dist {
					priority_queue.push(&queue, Dist_Pair{temp_dist, range1, range2})
				}
			}
		}
	}
	return mini_dist, true
}

// Precondition: `points` and `line` are valid.
@(private)
points_to_line_distance :: proc(
	points, line: [][2]f64,
	ruler: ^cheap_ruler.Cheap_Ruler,
	current_mini_dist: f64,
) -> (
	dist: f64,
	ok: bool,
) {
	mini_dist := support.min_num(current_mini_dist, cheap_ruler.cheap_ruler_distance(ruler, points[0], line[0]))
	if mini_dist == 0.0 {
		return mini_dist, true
	}

	queue := dist_queue()
	defer priority_queue.destroy(&queue)
	priority_queue.push(&queue, Dist_Pair{0.0, {0, len(points) - 1}, {0, len(line) - 1}})

	for pair in priority_queue.pop_safe(&queue) {
		range_a, range_b := pair.range_a, pair.range_b
		if pair.distance >= mini_dist {
			continue
		}

		// In case the set size are relatively small, we could use
		// brute-force directly
		if range_size(range_a) <= MIN_POINTS_SIZE && range_size(range_b) <= MIN_LINE_POINTS_SIZE {
			if !is_range_safe(range_a, len(points)) || !is_range_safe(range_b, len(line)) {
				support.log_event(.Error, LOG_TARGET_STYLE, "Index is out of range")
				return 0, false
			}
			sub_line := line[range_b.start:range_b.end + 1]
			for p in points[range_a.start:range_a.end + 1] {
				mini_dist = support.min_num(mini_dist, point_to_line_distance(p, sub_line, ruler))
				if mini_dist == 0.0 {
					return 0.0, true
				}
			}
		} else {
			a0, a1 := split_range(range_a, false)
			b0, b1 := split_range(range_b, true)
			pairs := split_pairs({a0, a1}, {b0, b1})
			for range1, range2 in split_pairs_next(&pairs) {
				bbox1, bbox2 := range_bbox(points, range1), range_bbox(line, range2)
				temp_dist := bbox_to_bbox_distance(&bbox1, &bbox2, ruler) or_return
				if temp_dist < mini_dist {
					priority_queue.push(&queue, Dist_Pair{temp_dist, range1, range2})
				}
			}
		}
	}
	return mini_dist, true
}

@(private = "file")
points_to_lines_distance :: proc(
	points: [][2]f64,
	lines: []Line_String,
	ruler: ^cheap_ruler.Cheap_Ruler,
) -> (
	dist: f64,
	ok: bool,
) {
	dist = INFINITE_DISTANCE
	for line in lines {
		line_dist := points_to_line_distance(points, line[:], ruler, dist) or_return
		dist = support.min_num(dist, line_dist)
		if dist == 0.0 {
			return dist, true
		}
	}
	return dist, true
}

@(private = "file")
line_to_lines_distance :: proc(
	line: [][2]f64,
	lines: []Line_String,
	ruler: ^cheap_ruler.Cheap_Ruler,
) -> (
	dist: f64,
	ok: bool,
) {
	dist = INFINITE_DISTANCE
	for l in lines {
		line_dist := line_to_line_distance(line, l[:], ruler, dist) or_return
		dist = support.min_num(dist, line_dist)
		if dist == 0.0 {
			return dist, true
		}
	}
	return dist, true
}

// `ok` is false when either geometry is invalid, or `geo_set` is a collection.
@(private)
points_to_geometry_distance :: proc(points: [][2]f64, geo_set: ^Geometry) -> (dist: f64, ok: bool) {
	if !is_multi_point_valid(points) {
		return 0, false
	}
	ruler := cheap_ruler.cheap_ruler_make(points[0].y, .Meters)
	switch &g in geo_set {
	case [2]f64:
		point := [1][2]f64{g}
		return points_to_points_distance(point[:], points, &ruler)
	case Geometry_Multi_Point:
		if !is_multi_point_valid(g[:]) {
			return 0, false
		}
		return points_to_points_distance(points, g[:], &ruler)
	case Geometry_Line_String:
		if !is_line_string_valid(g[:]) {
			return 0, false
		}
		return points_to_line_distance(points, g[:], &ruler, INFINITE_DISTANCE)
	case Multi_Line_String:
		for line in g {
			if !is_line_string_valid(line[:]) {
				return 0, false
			}
		}
		return points_to_lines_distance(points, g[:], &ruler)
	case Bounded_Polygon:
		if !is_polygon_valid(g.rings[:]) {
			return 0, false
		}
		return points_to_polygon_distance(points, &g, &ruler, INFINITE_DISTANCE)
	case [dynamic]Bounded_Polygon:
		dist = INFINITE_DISTANCE
		for &polygon in g {
			if !is_polygon_valid(polygon.rings[:]) {
				return 0, false
			}
			temp_dist := points_to_polygon_distance(points, &polygon, &ruler, dist) or_return
			dist = support.min_num(dist, temp_dist)
			if dist == 0.0 {
				return dist, true
			}
		}
		return dist, true
	case Geometry_Collection:
	}
	return 0, false
}

// `ok` is false when either geometry is invalid, or `geo_set` is a collection.
@(private)
line_to_geometry_distance :: proc(line: [][2]f64, geo_set: ^Geometry) -> (dist: f64, ok: bool) {
	if !is_line_string_valid(line) {
		return 0, false
	}
	ruler := cheap_ruler.cheap_ruler_make(line[0].y, .Meters)
	switch &g in geo_set {
	case [2]f64:
		point := [1][2]f64{g}
		return points_to_line_distance(point[:], line, &ruler, INFINITE_DISTANCE)
	case Geometry_Multi_Point:
		if !is_multi_point_valid(g[:]) {
			return 0, false
		}
		return points_to_line_distance(g[:], line, &ruler, INFINITE_DISTANCE)
	case Geometry_Line_String:
		if !is_line_string_valid(g[:]) {
			return 0, false
		}
		return line_to_line_distance(line, g[:], &ruler, INFINITE_DISTANCE)
	case Multi_Line_String:
		for l in g {
			if !is_line_string_valid(l[:]) {
				return 0, false
			}
		}
		return line_to_lines_distance(line, g[:], &ruler)
	case Bounded_Polygon:
		if !is_polygon_valid(g.rings[:]) {
			return 0, false
		}
		return line_to_polygon_distance(line, &g, &ruler, INFINITE_DISTANCE)
	case [dynamic]Bounded_Polygon:
		dist = INFINITE_DISTANCE
		for &polygon in g {
			if !is_polygon_valid(polygon.rings[:]) {
				return 0, false
			}
			temp_dist := line_to_polygon_distance(line, &polygon, &ruler, dist) or_return
			dist = support.min_num(dist, temp_dist)
			if dist == 0.0 {
				return dist, true
			}
		}
		return dist, true
	case Geometry_Collection:
	}
	return 0, false
}

// `ok` is false when either geometry is invalid, or `geo_set` is a collection.
@(private)
polygon_to_geometry_distance :: proc(
	polygon: ^Bounded_Polygon,
	geo_set: ^Geometry,
	current_mini_dist: f64,
) -> (
	dist: f64,
	ok: bool,
) {
	if !is_polygon_valid(polygon.rings[:]) {
		return 0, false
	}
	first := polygon.rings[0][0]
	ruler := cheap_ruler.cheap_ruler_make(first.y, .Meters)
	switch &g in geo_set {
	case [2]f64:
		return point_to_polygon_distance(g, polygon.rings[:], &ruler), true
	case Geometry_Multi_Point:
		if is_multi_point_valid(g[:]) {
			return points_to_polygon_distance(g[:], polygon, &ruler, current_mini_dist)
		}
	case Geometry_Line_String:
		if is_line_string_valid(g[:]) {
			return line_to_polygon_distance(g[:], polygon, &ruler, current_mini_dist)
		}
	case Multi_Line_String:
		dist = current_mini_dist
		for line in g {
			if !is_line_string_valid(line[:]) {
				return 0, false
			}
			temp_dist := line_to_polygon_distance(line[:], polygon, &ruler, dist) or_return
			if temp_dist == 0.0 {
				return temp_dist, true
			}
			dist = support.min_num(dist, temp_dist)
		}
		return dist, true
	case Bounded_Polygon:
		if is_polygon_valid(g.rings[:]) {
			return polygon_to_polygon_distance(polygon, &g, &ruler, current_mini_dist)
		}
	case [dynamic]Bounded_Polygon:
		// Seed with a cheap vertex-to-vertex upper bound so distant polygons skip exact edge checks.
		dist = current_mini_dist
		for &polygon1 in g {
			if !is_polygon_valid(polygon1.rings[:]) {
				return 0, false
			}
			dist = support.min_num(dist, cheap_ruler.cheap_ruler_distance(&ruler, first, polygon1.rings[0][0]))
			if dist == 0.0 {
				return 0.0, true
			}
		}
		for &polygon1 in g {
			temp_dist := polygon_to_polygon_distance(polygon, &polygon1, &ruler, dist) or_return
			if temp_dist == 0.0 {
				return temp_dist, true
			}
			dist = support.min_num(dist, temp_dist)
		}
		return dist, true
	case Geometry_Collection:
	}
	return 0, false
}

// The distance from the feature, in `canonical` of the world square of
// `world`, to the nearest of `geo_sets`; nil when the feature's geometry
// or one of theirs is invalid. Fails for a feature geometry that can't be
// decoded, and with the error of `convert_geometry` for a point feature
// without rings. The error lives in temp memory.
@(private = "file")
calculate_distance :: proc(
	feature: ^Geometry_Tile_Feature,
	canonical: Canonical_Tile_ID,
	world: ^World_Mapping,
	geo_sets: []Geometry,
) -> (
	distance: Maybe(f64),
	err: Evaluation_Error,
) {
	geometries, geometries_err := geometry_tile_feature_geometries(feature)
	if geometries_err != nil {
		return nil, evaluation_error_make(geometries_err.message)
	}
	lng_lat, convert_err := convert_geometry(geometry_tile_feature_feature_type(feature), geometries, canonical, world)
	if convert_err != nil {
		b := strings.builder_make(context.temp_allocator)
		out_of_range_format(&b, convert_err)
		return nil, evaluation_error_make(strings.to_string(b))
	}
	defer geo_types.geometry_destroy(&lng_lat)
	geometry_ := geometry_from_geo(&lng_lat)
	defer geometry_destroy(&geometry_)
	dist := INFINITE_DISTANCE
	for &geo_set in geo_sets {
		temp_dist, ok := geometry_to_geometry_distance(&geometry_, &geo_set, dist)
		if !ok {
			return nil, nil
		}
		if temp_dist == 0.0 {
			return temp_dist, nil
		}
		dist = support.min_num(dist, temp_dist)
	}
	return dist, nil
}

@(private = "file")
geometry_to_geometry_distance :: proc(
	geometry_: ^Geometry,
	geo_set: ^Geometry,
	current_mini_dist: f64,
) -> (
	dist: f64,
	ok: bool,
) {
	switch &g in geometry_ {
	case [2]f64:
		point := [1][2]f64{g}
		return points_to_geometry_distance(point[:], geo_set)
	case Geometry_Multi_Point:
		return points_to_geometry_distance(g[:], geo_set)
	case Geometry_Line_String:
		return line_to_geometry_distance(g[:], geo_set)
	case Multi_Line_String:
		dist = current_mini_dist
		for line in g {
			temp_dist := line_to_geometry_distance(line[:], geo_set) or_return
			if temp_dist == 0.0 {
				return temp_dist, true
			}
			dist = support.min_num(dist, temp_dist)
		}
		return dist, true
	case Bounded_Polygon:
		return polygon_to_geometry_distance(&g, geo_set, current_mini_dist)
	case [dynamic]Bounded_Polygon:
		dist = current_mini_dist
		for &polygon in g {
			temp_dist := polygon_to_geometry_distance(&polygon, geo_set, dist) or_return
			if temp_dist == 0.0 {
				return temp_dist, true
			}
			dist = support.min_num(dist, temp_dist)
		}
		return dist, true
	case Geometry_Collection:
	}
	return 0, false
}

// The GeoJSON argument of `["distance", GeoJSONObj]`; `ok` false, with an
// error in `ctx`, otherwise. Returns memory from `allocator`; free it with
// `geojson.geo_json_destroy`.
@(private = "file")
parse_value :: proc(
	value: ^Convertible,
	ctx: ^Parsing_Context,
	allocator := context.allocator,
) -> (
	geojson_: geojson.Geo_Json,
	ok: bool,
) {
	if convertible_is_array(value) {
		// object value, quoted with ["distance", GeoJSONObj]
		length := convertible_array_length(value)
		if length != 2 {
			parsing_context_error(
				ctx,
				fmt.tprintf("'distance' expression requires one argument, but found %d instead.", length - 1),
			)
			return {}, false
		}

		// Parse geometry info
		argument := convertible_array_member(value, 1)
		if convertible_is_object(&argument) {
			error: Convertible_Error
			defer convertible_error_destroy(&error)
			geojson_, ok = convertible_to_geojson(&argument, &error, allocator)
			if ok && error.message == "" {
				return geojson_, true
			}
			if ok {
				geojson.geo_json_destroy(&geojson_, allocator)
			}
			parsing_context_error(ctx, error.message)
		}
	}
	parsing_context_error(ctx, `'distance' expression needs to be an array with format ["distance", GeoJSONObj].`)
	return {}, false
}

@(private)
NO_SUPPORTED_GEOMETRY :: "'distance' expression requires valid geojson that contains Point/LineString/Polygon geometries."

// The distance in meters from the feature to the nearest of a GeoJSON
// value's geometries.
//
// Owns its GeoJSON and geometries, both from `allocator`; free it with
// `distance_destroy`.
@(private)
Distance :: struct {
	geojson_source: geojson.Geo_Json, // Owned.
	geometries:     [dynamic]Geometry, // Owned.
	allocator:      runtime.Allocator,
}

// Returns memory from `allocator`; free it with `distance_destroy`.
@(private)
distance_clone :: proc(d: ^Distance, allocator := context.allocator) -> Distance {
	geometries := make([dynamic]Geometry, 0, len(d.geometries), allocator)
	for &g in d.geometries {
		append(&geometries, geometry_clone(&g, allocator))
	}
	return Distance {
		geojson_source = geojson.geo_json_clone(&d.geojson_source, allocator),
		geometries = geometries,
		allocator = allocator,
	}
}

@(private)
distance_destroy :: proc(d: ^Distance) {
	geojson.geo_json_destroy(&d.geojson_source, d.allocator)
	support.destroy_list(&d.geometries, geometry_destroy)
	d^ = {}
}

@(private)
distance_equal :: proc(a, b: ^Distance) -> bool {
	if !geojson.geo_json_equal(&a.geojson_source, &b.geojson_source) || len(a.geometries) != len(b.geometries) {
		return false
	}
	for &g, i in a.geometries {
		geometry_equal(&g, &b.geometries[i]) or_return
	}
	return true
}

// A `distance` crosses as the style writes it, and finds its geometry again.
// impl(Wire)
@(private)
distance_write :: proc(self: ^Distance, w: ^mln_wire.Writer) {
	value := distance_serialize(self)
	defer feature_value_destroy(&value)
	feature_value_write(&value, w)
}

// Reads what `distance_write` wrote, into memory from `context.allocator`.
// impl(Wire)
@(private)
distance_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Distance {
	style_value := feature_value_read(Feature_Value, r) or_return
	distance, err := distance_try_from_feature_value(style_value)
	if err != nil {
		mln_wire.reader_fail(r, "invalid distance GeoJSON")
		return {}, false
	}
	return distance, true
}

// The `distance` of a style value as `distance_serialize` writes it. Takes
// ownership of `value`. The error, the parse errors joined, lives in temp
// memory. Returns memory from `allocator`; free it with `distance_destroy`.
@(private)
distance_try_from_feature_value :: proc(
	value: Feature_Value,
	allocator := context.allocator,
) -> (
	distance: Distance,
	err: Maybe(string),
) {
	value := value
	defer feature_value_destroy(&value, allocator)
	ctx := parsing_context_without_functions(allocator)
	defer parsing_context_destroy(&ctx)
	convertible := convertible_from_t(&value)
	if geojson_source, parsed := parse_value(&convertible, &ctx, allocator); parsed {
		if distance_, ok := distance_from_source(geojson_source, &ctx, allocator); ok {
			return distance_, nil
		}
	}
	return {}, parsing_context_combined_errors(&ctx, context.temp_allocator)
}

// `distance_serialize`, taking ownership of `distance`. Returns memory from
// `allocator`; free it with `feature_value_destroy`.
@(private)
feature_value_from_distance :: proc(distance: Distance, allocator := context.allocator) -> Feature_Value {
	distance := distance
	defer distance_destroy(&distance)
	return distance_serialize(&distance, allocator)
}

// Parses `["distance", GeoJSONObj]`; `ok` is false once the errors are in
// `ctx`.
@(private)
distance_parse :: proc(value: ^Convertible, ctx: ^Parsing_Context) -> (expr: Expr, ok: bool) {
	parsed_value := parse_value(value, ctx, context.temp_allocator) or_return
	distance := distance_from_source(parsed_value, ctx, context.temp_allocator) or_return
	return expr_make(new_clone(distance, context.temp_allocator)), true
}

// The `distance` to every Point, `LineString` and Polygon geometry (or a
// multi- one) in a GeoJSON value, skipping its other geometries. One
// without such a geometry, or with an invalid geometry, is an error.
//
// Takes ownership of `geojson_source`, whose memory came from `allocator`.
// Returns memory from `allocator`; free it with `distance_destroy`.
@(private = "file")
distance_from_source :: proc(
	geojson_source: geojson.Geo_Json,
	ctx: ^Parsing_Context,
	allocator := context.allocator,
) -> (
	distance: Distance,
	ok: bool,
) {
	distance = Distance {
		geojson_source = geojson_source,
		geometries     = make([dynamic]Geometry, allocator),
		allocator      = allocator,
	}
	for source in geojson_geometries(&distance.geojson_source, context.temp_allocator) {
		geometry_, err := geometry(geojson.geometry_clone(source, allocator), allocator)
		if err != nil {
			b := strings.builder_make(context.temp_allocator)
			geojson.error_format(&b, err)
			parsing_context_error(ctx, strings.to_string(b))
			distance_destroy(&distance)
			return {}, false
		}
		defer geo_types.geometry_destroy(&geometry_)
		#partial switch to_feature_type(&geometry_) {
		case .Point, .Line_String, .Polygon:
			append(&distance.geometries, geometry_from_geo(&geometry_, allocator))
		}
	}
	if len(distance.geometries) == 0 {
		parsing_context_error(ctx, NO_SUPPORTED_GEOMETRY)
		distance_destroy(&distance)
		return {}, false
	}
	return distance, true
}

// The error lives in temp memory.
@(private)
distance_eval_num :: proc(self: ^Distance, params: ^Evaluation_Context) -> (value: f64, err: Evaluation_Error) {
	if params.feature == nil || params.canonical == nil {
		return 0, evaluation_error_make("distance expression requires valid feature and canonical information.")
	}
	feature := params.feature
	#partial switch geometry_tile_feature_feature_type(feature) {
	case .Point, .Line_String, .Polygon:
		result := calculate_distance(
			feature,
			params.canonical^,
			evaluation_context_world(params),
			self.geometries[:],
		) or_return
		if distance, ok := result.?; ok {
			assert(distance >= 0.0)
			return distance, nil
		}
	}
	return 0, evaluation_error_make(
		"distance expression currently only evaluates valid Point/LineString/Polygon geometries.",
	)
}

// `["distance", <the GeoJSON>]`. Returns memory from `allocator`; free it
// with `feature_value_destroy`.
@(private)
distance_serialize :: proc(self: ^Distance, allocator := context.allocator) -> Feature_Value {
	array := make([dynamic]Feature_Value, 0, 2, allocator)
	append(&array, feature_value_from_string("distance", allocator), distance_source_value(self, allocator))
	return array
}

// The GeoJSON, as a style value. Returns memory from `allocator`; free it
// with `feature_value_destroy`.
@(private = "file")
distance_source_value :: proc(self: ^Distance, allocator := context.allocator) -> Feature_Value {
	// Through the JSON text, which reads back as the same value; null if it
	// doesn't read.
	b := strings.builder_make(context.temp_allocator)
	s := serde_json.Serializer {
		b = &b,
	}
	geojson.geo_json_to_json(&s, &self.geojson_source)
	json_, _ := serde_json.from_str(strings.to_string(b), context.temp_allocator)
	return json_to_value(&json_, allocator)
}
