package mln_builtins

@(require) import "core:math" // feature: layer-fill-extrusion
@(require) import "core:math/linalg" // feature: layer-fill-extrusion
@(require) import "core:slice" // feature: layer-fill-extrusion
@(require) import "mln:support" // feature: layer-fill-extrusion
@(require) import glam "mln:third_party/glam" // feature: layer-fill-extrusion

// A roof's frame: the rectangle around its polygon that its ridge and
// slopes are laid out in.

// The rectangle around a polygon that its roof is laid out in. `u` runs
// along the ridge and `v` across it, the way the main slope faces: a quarter
// turn from `u`, clockwise on the map.
//
// Outside the `when`, as the signature of the tests' `frame` names it, which
// `-vet-when-shadowing` keeps outside too.
@(private)
Frame :: struct {
	center: [2]f64,
	u:      [2]f64,
	v:      [2]f64,
	// Half the rectangle's sides along `u` and along `v`.
	half_u: f64,
	half_v: f64,
}

when FEATURE_LAYER_FILL_EXTRUSION {
	// The smallest extent of a frame that a roof is laid out in, in tile units.
	@(private = "file")
	MIN_HALF_EXTENT :: f64(1e-6)

	// The frame of the polygon whose outer ring is `points`: the rectangle
	// around it with the given bearing, or the smallest rectangle around
	// it, its ridge along the longer side unless directed across it.
	// `ok` is false for points without an area. `hull` and `sorted` are scratch lists.
	@(private, require_results)
	frame_of :: proc(
		points: [][2]f64,
		direction: Direction,
		hull, sorted: ^[dynamic][2]f64,
	) -> (
		frame: Frame,
		ok: bool,
	) {
		u: [2]f64
		switch v in direction {
		case Direction_Facing:
			u = {v.y, -v.x}
		case Direction_Along, Direction_Across:
			convex_hull(points, hull, sorted)
			axis := longest_axis(hull[:]) or_return
			_, is_across := direction.(Direction_Across)
			u = glam.d_vec2_perp(axis) if is_across else axis
		}
		v := glam.d_vec2_perp(u)
		min_, max_: [2]f64 = math.INF_F64, math.NEG_INF_F64
		for p in points {
			local_ := [2]f64{linalg.dot(p, u), linalg.dot(p, v)}
			min_ = glam.d_vec2_min(min_, local_)
			max_ = glam.d_vec2_max(max_, local_)
		}
		half := (max_ - min_) / 2.0
		// Not of an empty ring, whose extent isn't a number.
		if !(half.x > MIN_HALF_EXTENT && half.y > MIN_HALF_EXTENT && support.is_finite(half)) {
			return {}, false
		}
		middle := (min_ + max_) / 2.0
		return {center = u * middle.x + v * middle.y, u = u, v = v, half_u = half.x, half_v = half.y}, true
	}

	// The shorter of the frame's half sides.
	@(private, require_results)
	frame_half_span :: proc(self: ^Frame) -> f64 {
		return support.min_num(self.half_u, self.half_v)
	}

	// The corners of the frame grown by `margin` on every side, in order
	// around it.
	@(private, require_results)
	frame_corners :: proc(self: ^Frame, margin: f64) -> [4][2]f64 {
		u, v := self.u * (self.half_u + margin), self.v * (self.half_v + margin)
		return {self.center - u - v, self.center + u - v, self.center + u + v, self.center - u + v}
	}

	// Makes `hull` the convex hull of `points`, without the points on its
	// sides, in the order that keeps its inside on the side of
	// `glam.d_vec2_perp` of each edge. `sorted` is a list to sort the points in.
	@(private = "file")
	convex_hull :: proc(points: [][2]f64, hull, sorted: ^[dynamic][2]f64) {
		clear(sorted)
		append(sorted, ..points)
		support.sort_unstable_by_cmp(sorted[:], proc(a, b: [2]f64) -> slice.Ordering {
			if order := support.total_cmp(a.x, b.x); order != .Equal {
				return order
			}
			return support.total_cmp(a.y, b.y)
		})
		resize(sorted, len(slice.unique(sorted[:])))
		clear(hull)
		if len(sorted) < 3 {
			append(hull, ..sorted[:])
			return
		}
		// One half of the hull, then the other back, each without its last
		// point, which starts the other.
		half_add :: proc(hull: ^[dynamic][2]f64, first: int, p: [2]f64) {
			for len(hull) - first >= 2 {
				a, b := hull[len(hull) - 2], hull[len(hull) - 1]
				if !(linalg.cross(b - a, p - a) <= 0.0) {
					break
				}
				pop(hull)
			}
			append(hull, p)
		}
		first := len(hull)
		for p in sorted {
			half_add(hull, first, p)
		}
		pop(hull)
		first = len(hull)
		#reverse for p in sorted {
			half_add(hull, first, p)
		}
		pop(hull)
	}

	// The direction of the longer side of the smallest rectangle around the
	// convex polygon `hull` (`convex_hull`), which has a side along one of
	// the polygon's edges: of the two ways along it, the one that points east,
	// or south for a side that runs north to south, so that a polygon has the
	// same axis whichever vertex its ring starts at. `ok` is false for a hull without
	// an area.
	@(private = "file", require_results)
	longest_axis :: proc(hull: [][2]f64) -> (axis: [2]f64, ok: bool) {
		// How far `p` is along `axis`, or against it.
		key :: proc(p, axis: [2]f64, against: bool) -> f64 {
			dot := linalg.dot(p, axis)
			return -dot if against else dot
		}
		// The last of the vertices farthest along `axis`.
		farthest :: proc(hull: [][2]f64, axis: [2]f64, against: bool) -> int {
			best := 0
			for i in 1 ..< len(hull) {
				if support.total_cmp(key(hull[best], axis, against), key(hull[i], axis, against)) != .Greater {
					best = i
				}
			}
			return best
		}
		// The hull's vertex after `from` that is farthest along `axis`: as the
		// edge turns around the hull, so do the vertices farthest from it.
		advance :: proc(hull: [][2]f64, from: int, axis: [2]f64, against: bool) -> int {
			at := from
			for _ in 0 ..< len(hull) {
				next := (at + 1) % len(hull)
				if key(hull[next], axis, against) <= key(hull[at], axis, against) {
					break
				}
				at = next
			}
			return at
		}

		count := len(hull)
		if count < 3 {
			return {}, false
		}
		// The area and the axis of the smallest rectangle so far, once there is one.
		found := false
		least: f64
		ahead, across, behind := 0, 0, 0
		for i in 0 ..< count {
			a, b := hull[i], hull[(i + 1) % count]
			along := glam.d_vec2_try_normalize(b - a) or_continue
			side := glam.d_vec2_perp(along)
			if !found {
				ahead = farthest(hull, along, false)
				across = farthest(hull, side, false)
				behind = farthest(hull, along, true)
			} else {
				ahead = advance(hull, ahead, along, false)
				across = advance(hull, across, side, false)
				behind = advance(hull, behind, along, true)
			}
			length := linalg.dot(hull[ahead] - hull[behind], along)
			width := linalg.dot(hull[across] - a, side)
			area := length * width
			// A rectangle has to be smaller by more than rounding to replace
			// the first one found, so that a square keeps its first edge's.
			if !found || area < least - 1e-9 * support.max_num(least, 1.0) {
				found = true
				least, axis = area, along if length >= width else side
			}
		}
		if !found {
			return {}, false
		}
		if axis.x < -1e-9 || (abs(axis.x) <= 1e-9 && axis.y < 0.0) {
			axis = -axis
		}
		if !(least > 0.0) {
			return {}, false
		}
		return axis, true
	}
}
