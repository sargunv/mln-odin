package mln_builtins

import "base:runtime"
import "core:slice"
import "mln:support"

// Ranks a line's points for simplification, by Douglas-Peucker.

// Stores the first zoom at which the point's squared distance from the
// replacement segment exceeds the squared tolerance, of those that
// `tolerances` holds for each zoom. Comparing in f64 here keeps the zoom
// decision exact without storing the distance on every point. A height counts
// `height_scale` world units per meter.
@(private)
simplify :: proc(points: []Vertex, tolerances: []f64, height_scale: f64) {
	if height_scale == 0.0 {
		rank(2, points, tolerances, height_scale)
	} else {
		rank(3, points, tolerances, height_scale)
	}
}

// `simplify`, by the points' positions in `N` dimensions.
@(private = "file")
rank :: proc($N: int, points: []Vertex, tolerances: []f64, height_scale: f64) {
	position :: proc(v: Vertex, height_scale: f64) -> [N]f64 {
		when N == 2 {
			return {v.x, v.y}
		} else {
			return {v.x, v.y, f64(v.meters) * height_scale}
		}
	}
	if len(points) == 0 {
		return
	}
	last_point := len(points) - 1
	points[0].min_zoom = 0
	points[last_point].min_zoom = 0
	if len(tolerances) == 0 {
		return
	}
	sq_tolerance := tolerances[len(tolerances) - 1]

	// A feature collection simplifies a line at a time: each gives its ranges
	// back, and nothing here outlives the call.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ranges := make([dynamic][2]int, 0, 16, context.temp_allocator)
	append(&ranges, [2]int{0, last_point})
	for len(ranges) > 0 {
		range := pop(&ranges)
		first, last := range[0], range[1]
		a, b := position(points[first], height_scale), position(points[last], height_scale)
		mid := first + (last - first) / 2
		farthest: Maybe(int)
		max_sq_dist := sq_tolerance
		min_pos_to_mid := 0
		for i in first + 1 ..< last {
			sq_dist := sq_seg_dist(position(points[i], height_scale), a, b)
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
			zoom, _ := support.binary_search_by(
				tolerances,
				max_sq_dist,
				proc(tolerance: f64, sq_dist: f64) -> slice.Ordering {
					return .Less if tolerance >= sq_dist else .Greater
				},
			)
			points[index].min_zoom = u8(zoom)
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
sq_seg_dist :: proc(p, a, b: [$N]f64) -> f64 {
	dot :: proc(a, b: [N]f64) -> f64 {
		when N == 2 {
			return a.x * b.x + a.y * b.y
		} else {
			return a.x * b.x + a.y * b.y + a.z * b.z
		}
	}
	ab := b - a
	nearest := a
	if length_squared := dot(ab, ab); length_squared != 0.0 {
		t := dot(p - a, ab) / length_squared
		if t > 1.0 {
			nearest = b
		} else if t > 0.0 {
			nearest = a + ab * t
		}
	}
	d := p - nearest
	return dot(d, d)
}
