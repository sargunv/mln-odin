package mln_builtins

import "core:slice"
import "mln:support"

// Ranks a line's points for simplification, by Douglas-Peucker.

// Stores the first zoom at which the point's squared distance from the
// replacement segment exceeds the squared tolerance, of those that
// `tolerances` holds for each zoom. Comparing in f64 here keeps the zoom
// decision exact without storing the distance on every point. A height counts
// `height_scale` world units per meter; `meters` may be empty. `ranges` is a stack
// of the caller's that the next line uses again.
@(private)
simplify :: proc(
	coords: [][2]f64,
	min_zoom: []u8,
	meters: []f32,
	tolerances: []f64,
	height_scale: f64,
	ranges: ^[dynamic][2]int,
) {
	if height_scale == 0.0 || len(meters) == 0 {
		rank(2, coords, min_zoom, meters, tolerances, height_scale, ranges)
	} else {
		rank(3, coords, min_zoom, meters, tolerances, height_scale, ranges)
	}
}

// `simplify`, by the points' positions in `N` dimensions.
@(private = "file")
rank :: proc(
	$N: int,
	coords: [][2]f64,
	min_zoom: []u8,
	meters: []f32,
	tolerances: []f64,
	height_scale: f64,
	ranges: ^[dynamic][2]int,
) {
	position :: #force_inline proc(coords: [][2]f64, meters: []f32, i: int, height_scale: f64) -> [N]f64 {
		when N == 2 {
			return coords[i]
		} else {
			return {coords[i].x, coords[i].y, f64(meters[i]) * height_scale}
		}
	}
	if len(coords) == 0 {
		return
	}
	last_point := len(coords) - 1
	min_zoom[0] = 0
	min_zoom[last_point] = 0
	if last_point <= 1 || len(tolerances) == 0 {
		return
	}
	sq_tolerance := tolerances[len(tolerances) - 1]

	clear(ranges)
	append(ranges, [2]int{0, last_point})
	for len(ranges) > 0 {
		range := pop(ranges)
		first, last := range[0], range[1]
		a := position(coords, meters, first, height_scale)
		segment := segment_make(a, position(coords, meters, last, height_scale))
		mid := first + (last - first) / 2
		farthest: Maybe(int)
		max_sq_dist := sq_tolerance
		min_pos_to_mid := 0
		for i in first + 1 ..< last {
			sq_dist := sq_seg_dist(position(coords, meters, i, height_scale), segment)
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
			min_zoom[index] = u8(zoom)
			if index - first > 1 {
				append(ranges, [2]int{first, index})
			}
			if last - index > 1 {
				append(ranges, [2]int{index, last})
			}
		}
	}
}

// A segment that points' distances are taken from.
@(private = "file")
Segment :: struct($N: int) {
	a, b, ab:       [N]f64,
	length_squared: f64,
}

@(private = "file", require_results)
segment_make :: proc(a, b: [$N]f64) -> Segment(N) {
	ab := b - a
	return {a, b, ab, dot(ab, ab)}
}

@(private = "file", require_results)
dot :: #force_inline proc(a, b: [$N]f64) -> f64 {
	when N == 2 {
		return a.x * b.x + a.y * b.y
	} else {
		return a.x * b.x + a.y * b.y + a.z * b.z
	}
}

// The squared distance from `p` to the segment.
@(private = "file", require_results)
sq_seg_dist :: #force_inline proc(p: [$N]f64, segment: Segment(N)) -> f64 {
	nearest := segment.a
	if segment.length_squared != 0.0 {
		t := dot(p - segment.a, segment.ab) / segment.length_squared
		if t > 1.0 {
			nearest = segment.b
		} else if t > 0.0 {
			nearest = segment.a + segment.ab * t
		}
	}
	d := p - nearest
	return dot(d, d)
}
