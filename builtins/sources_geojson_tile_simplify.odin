package mln_builtins

import "base:runtime"

// Ranks a line's points for simplification, by Douglas-Peucker.

// Sets each point's importance: its squared distance from the segment that
// Douglas-Peucker would replace it with, for the points farther than
// `tolerance`, and 1 for the ends. The others keep theirs.
@(private)
simplify :: proc(points: []Vertex, tolerance: f64) {
	if len(points) == 0 {
		return
	}
	last_point := len(points) - 1
	points[0].importance = 1.0
	points[last_point].importance = 1.0

	// A feature collection simplifies a line at a time: each gives its ranges
	// back, and nothing here outlives the call.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	sq_tolerance := tolerance * tolerance
	ranges := make([dynamic][2]int, 0, 16, context.temp_allocator)
	append(&ranges, [2]int{0, last_point})
	for len(ranges) > 0 {
		range := pop(&ranges)
		first, last := range[0], range[1]
		a, b := points[first], points[last]
		mid := first + (last - first) / 2
		farthest: Maybe(int)
		max_sq_dist := sq_tolerance
		min_pos_to_mid := 0
		for i in first + 1 ..< last {
			sq_dist := sq_seg_dist(points[i], a, b)
			if sq_dist > max_sq_dist {
				farthest = i
				max_sq_dist = sq_dist
				min_pos_to_mid = abs(i - mid)
			} else if sq_dist == max_sq_dist && farthest != nil {
				// Of points equally far, take the one nearest the middle, so
				// that degenerate lines don't recurse a level per point
				// (https://github.com/mapbox/geojson-vt/issues/104).
				pos_to_mid := abs(i - mid)
				if pos_to_mid < min_pos_to_mid {
					farthest = i
					min_pos_to_mid = pos_to_mid
				}
			}
		}
		if index, ok := farthest.?; ok {
			points[index].importance = max_sq_dist
			if index - first > 1 {
				append(&ranges, [2]int{first, index})
			}
			if last - index > 1 {
				append(&ranges, [2]int{index, last})
			}
		}
	}
}

// The squared distance from `p` to the segment from `a` to `b`.
@(private = "file", require_results)
sq_seg_dist :: proc(p, a, b: Vertex) -> f64 {
	x, y := a.x, a.y
	dx, dy := b.x - a.x, b.y - a.y
	if dx != 0.0 || dy != 0.0 {
		t := ((p.x - a.x) * dx + (p.y - a.y) * dy) / (dx * dx + dy * dy)
		if t > 1.0 {
			x, y = b.x, b.y
		} else if t > 0.0 {
			x += dx * t
			y += dy * t
		}
	}
	dx, dy = p.x - x, p.y - y
	return dx * dx + dy * dy
}
