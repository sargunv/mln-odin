package mln_third_party_skrifa

// Apply edge hints to an outline.
//
// This happens in three passes:
// 1. Align points that are directly attached to edges. These are the points
//    which originally generated the edge and are coincident with the edge
//    coordinate (within a threshold) for a given axis. This may include
//    points that were originally classified as weak.
// 2. Interpolate non-weak points that were not touched by the previous pass.
//    This searches for the edges that enclose the point and interpolates the
//    coordinate based on the adjustment applied to those edges.
// 3. Interpolate remaining untouched points. These are generally the weak
//    points: those that are very near other points or lacking a dominant
//    inward or outward direction.
//
// The final result is a fully hinted outline.
//
// A pass returns false when an index out of bounds ended it early.

import read_fonts "mln:third_party/read_fonts"

// Align all points of an edge to the same coordinate value.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1324>
@(private)
align_edge_points :: proc(outline: ^Outline, axis: ^Topo_Axis, group: Script_Group, scale: ^Scale) -> bool {
	edges := axis.edges[:]
	segments := axis.segments[:]
	points := outline.points[:]
	// Snapping is configurable for CJK
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L2195>
	snap :=
		group == .Default ||
		(axis.dim == .Horizontal && .Horizontal_Snap in scale.flags) ||
		(axis.dim == .Vertical && .Vertical_Snap in scale.flags)
	for &segment in segments {
		edge := segment_edge(&segment, edges)
		if edge == nil {
			continue
		}
		delta := edge.pos - edge.opos
		point_ix := int(segment.first_ix)
		last_ix := int(segment.last_ix)
		for {
			if point_ix >= len(points) {
				return false
			}
			point := &points[point_ix]
			if axis.dim == .Horizontal {
				if snap {
					point.x = edge.pos
				} else {
					point.x += delta
				}
				point.flags |= {.Touched_X}
			} else {
				if snap {
					point.y = edge.pos
				} else {
					point.y += delta
				}
				point.flags |= {.Touched_Y}
			}
			if point_ix == last_ix {
				break
			}
			point_ix = int(point.next_ix)
		}
	}
	return true
}

// Align the strong points; equivalent to the TrueType `IP` instruction.
//
// A nil `recorder` records nothing.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1399>
@(private)
align_strong_points :: proc(outline: ^Outline, axis: ^Topo_Axis, recorder: ^Hints_Recorder) -> bool {
	if len(axis.edges) == 0 {
		return true
	}
	dim := axis.dim
	touch_flag := read_fonts.Point_Flags{.Touched_X} if dim == .Horizontal else {.Touched_Y}
	points := outline.points[:]
	points_loop: for &point, point_ix in points {
		// Skip points that are already touched; do weak interpolation in the
		// next pass
		if point.flags & (touch_flag | {.Weak_Interpolation}) != {} {
			continue
		}
		u, ou := point.fx, point.ox
		if dim == .Vertical {
			u, ou = point.fy, point.oy
		}
		edges := axis.edges[:]
		// Is the point before the first edge?
		first_edge := &edges[0]
		before_delta := i32(first_edge.fpos) - u
		if before_delta >= 0 {
			if recorder != nil {
				hints_recorder_record_ip_before(recorder, dim, point_ix)
			}
			store_point(&point, dim, first_edge.pos - (first_edge.opos - ou))
			continue
		}
		// Is the point after the last edge?
		last_edge := &edges[len(edges) - 1]
		after_delta := u - i32(last_edge.fpos)
		if after_delta >= 0 {
			if recorder != nil {
				hints_recorder_record_ip_after(recorder, dim, point_ix)
			}
			store_point(&point, dim, last_edge.pos + (ou - last_edge.opos))
			continue
		}
		// Find enclosing edges; for a small number of edges, use a linear
		// search.
		// Note: this is actually critical for matching FreeType in cases where
		// we have more than one edge with the same fpos. When this happens,
		// linear and binary searches can produce different results.
		// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1489>
		min_ix := 0
		if len(edges) <= 8 {
			for &edge, ix in edges {
				if i32(edge.fpos) >= u {
					if i32(edge.fpos) == u {
						if recorder != nil {
							hints_recorder_record_ip_on(recorder, dim, point_ix, ix)
						}
						store_point(&point, dim, edge.pos)
						continue points_loop
					}
					min_ix = ix
					break
				}
			}
		} else {
			max_ix := len(edges)
			for min_ix < max_ix {
				mid_ix := (min_ix + max_ix) >> 1
				edge := &edges[mid_ix]
				fpos := i32(edge.fpos)
				if u < fpos {
					max_ix = mid_ix
				} else if u > fpos {
					min_ix = mid_ix + 1
				} else {
					// We are on an edge
					if recorder != nil {
						hints_recorder_record_ip_on(recorder, dim, point_ix, mid_ix)
					}
					store_point(&point, dim, edge.pos)
					continue points_loop
				}
			}
		}
		// Point is not on an edge
		if min_ix > 0 {
			before_ix := min_ix - 1
			edge_before := &edges[before_ix]
			before_pos := edge_before.pos
			before_fpos := i32(edge_before.fpos)
			if edge_before.scale == 0 {
				if min_ix >= len(edges) {
					return false
				}
				edge_after := &edges[min_ix]
				edge_before.scale = fixed_div(edge_after.pos - edge_before.pos, i32(edge_after.fpos) - before_fpos)
			}
			scale := edge_before.scale
			if recorder != nil {
				hints_recorder_record_ip_between(recorder, dim, point_ix, before_ix, min_ix)
			}
			store_point(&point, dim, before_pos + fixed_mul(u - before_fpos, scale))
		}
	}
	return true
}

// Align the weak points; equivalent to the TrueType `IUP` instruction.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1673>
@(private)
align_weak_points :: proc(outline: ^Outline, dim: Dimension) -> bool {
	touch_marker: read_fonts.Point_Flags
	if dim == .Horizontal {
		for &point in outline.points {
			point.u = point.x
			point.v = point.ox
		}
		touch_marker = {.Touched_X}
	} else {
		for &point in outline.points {
			point.u = point.y
			point.v = point.oy
		}
		touch_marker = {.Touched_Y}
	}
	for contour in outline.contours {
		points := outline_contour_points(outline, contour) or_return
		// Find first touched point
		first_touched_ix := -1
		for point, ix in points {
			if point.flags & touch_marker != {} {
				first_touched_ix = ix
				break
			}
		}
		if first_touched_ix < 0 {
			continue
		}
		last_ix := len(points) - 1
		point_ix := first_touched_ix
		last_touched_ix: int
		outer: for {
			// Skip any touched neighbors
			for point_ix < last_ix && points[point_ix + 1].flags & touch_marker != {} {
				point_ix += 1
			}
			last_touched_ix = point_ix
			// Find the next touched point
			point_ix += 1
			for {
				if point_ix > last_ix {
					break outer
				}
				if points[point_ix].flags & touch_marker != {} {
					break
				}
				point_ix += 1
			}
			iup_interpolate(points, last_touched_ix + 1, point_ix - 1, last_touched_ix, point_ix)
		}
		if last_touched_ix == first_touched_ix {
			// Special case: only one point was touched
			iup_shift(points, 0, last_ix, first_touched_ix)
		} else {
			// Interpolate the remainder
			if last_touched_ix < last_ix {
				iup_interpolate(points, last_touched_ix + 1, last_ix, last_touched_ix, first_touched_ix)
			}
			if first_touched_ix > 0 {
				iup_interpolate(points, 0, first_touched_ix - 1, last_touched_ix, first_touched_ix)
			}
		}
	}
	// Save interpolated values
	if dim == .Horizontal {
		for &point in outline.points {
			point.x = point.u
		}
	} else {
		for &point in outline.points {
			point.y = point.u
		}
	}
	return true
}

@(private = "file")
store_point :: #force_inline proc(point: ^Point, dim: Dimension, u: i32) {
	if dim == .Horizontal {
		point.x = u
		point.flags |= {.Touched_X}
	} else {
		point.y = u
		point.flags |= {.Touched_Y}
	}
}

// Shift original coordinates of all points between `p1_ix` and `p2_ix`
// (inclusive) to get hinted coordinates using the same difference as
// given by the point at `ref_ix`.
//
// The `u` and `v` members are the current and original coordinate values,
// respectively.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1578>
@(private = "file")
iup_shift :: proc(points: []Point, p1_ix: int, p2_ix: int, ref_ix: int) {
	if ref_ix >= len(points) {
		return
	}
	ref_point := &points[ref_ix]
	delta := ref_point.u - ref_point.v
	if delta == 0 || p1_ix > ref_ix {
		return
	}
	for &point in points[p1_ix:ref_ix] {
		point.u = point.v + delta
	}
	if p2_ix >= len(points) || ref_ix > p2_ix {
		return
	}
	for &point in points[ref_ix + 1:p2_ix + 1] {
		point.u = point.v + delta
	}
}

// Interpolate the original coordinates all of points between `p1_ix` and
// `p2_ix` (inclusive) to get hinted coordinates, using the points at
// `ref1_ix` and `ref2_ix` as the reference points.
//
// The `u` and `v` members are the current and original coordinate values,
// respectively.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1605>
@(private = "file")
iup_interpolate :: proc(points: []Point, p1_ix: int, p2_ix: int, ref1_ix: int, ref2_ix: int) {
	if p1_ix > p2_ix || p2_ix >= len(points) || ref1_ix >= len(points) || ref2_ix >= len(points) {
		return
	}
	ref_point1 := &points[ref1_ix]
	ref_point2 := &points[ref2_ix]
	if ref_point1.v > ref_point2.v {
		ref_point1, ref_point2 = ref_point2, ref_point1
	}
	u1, v1 := ref_point1.u, ref_point1.v
	u2, v2 := ref_point2.u, ref_point2.v
	d1 := u1 - v1
	d2 := u2 - v2
	if u1 == u2 || v1 == v2 {
		for &point in points[p1_ix:p2_ix + 1] {
			if point.v <= v1 {
				point.u = point.v + d1
			} else if point.v >= v2 {
				point.u = point.v + d2
			} else {
				point.u = u1
			}
		}
	} else {
		scale := fixed_div(u2 - u1, v2 - v1)
		for &point in points[p1_ix:p2_ix + 1] {
			if point.v <= v1 {
				point.u = point.v + d1
			} else if point.v >= v2 {
				point.u = point.v + d2
			} else {
				point.u = u1 + fixed_mul(point.v - v1, scale)
			}
		}
	}
}
