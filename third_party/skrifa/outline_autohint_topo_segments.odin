package mln_third_party_skrifa

// Segment computation and linking.
//
// A segment is a series of at least two consecutive points that are
// appropriately aligned along a coordinate axis.
//
// The linking stage associates pairs of segments to form stems and
// identifies serifs with a post-process pass.

import read_fonts "mln:third_party/read_fonts"

// Bounds for score, position and coordinate values.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1598>
@(private)
MAX_SCORE :: i32(32000)
@(private)
MIN_SCORE :: i32(-32000)

// Computes segments for the Latin writing system.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1537>
//
// `group` is unused: the CJK round segment detection it selects is never
// actually executed due to a bug in FreeType. See point 2 at
// <https://github.com/googlefonts/fontations/issues/1129>.
@(private)
compute_segments :: proc(outline: ^Outline, axis: ^Topo_Axis, group: Script_Group) -> bool {
	assign_point_uvs(outline, axis.dim)
	build_segments(outline, axis) or_return
	adjust_segment_heights(outline, axis)
	return true
}

// Link segments to form stems and serifs.
//
// If `max_width` is provided, use it to refine the scoring function.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1990>
@(private)
link_segments :: proc(outline: ^Outline, axis: ^Topo_Axis, scale: i32, group: Script_Group, max_width: Maybe(i32)) {
	if group == .Default {
		link_segments_default(outline, axis, max_width)
	} else {
		link_segments_cjk(outline, axis, scale)
	}
}

// Link segments to form stems and serifs.
//
// If `max_width` is provided, use it to refine the scoring function.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1990>
@(private = "file")
link_segments_default :: proc(outline: ^Outline, axis: ^Topo_Axis, max_width: Maybe(i32)) {
	max_width := max_width.? or_else 0
	// Heuristic value to set up a minimum for overlapping
	len_threshold := max(derived_constant(outline.units_per_em, 8), 1)
	// Heuristic value to weight lengths
	len_score := derived_constant(outline.units_per_em, 6000)
	// Heuristic value to weight distances (not a latin constant since
	// it works on multiples of stem width)
	dist_score := i32(3000)
	// Compare each segment to the others.. O(n^2)
	segments := axis.segments[:]
	for ix1 in 0 ..< len(segments) {
		if segments[ix1].dir != axis.major_dir {
			continue
		}
		pos1 := i32(segments[ix1].pos)
		// Search for stems having opposite directions with seg1 to the
		// "left" of seg2
		for ix2 in 0 ..< len(segments) {
			seg1 := segments[ix1]
			seg2 := segments[ix2]
			pos2 := i32(seg2.pos)
			if direction_is_opposite(seg1.dir, seg2.dir) && pos2 > pos1 {
				// Compute distance between the segments
				// Note: the min/max functions chosen here are intentional
				min_ := i32(max(seg1.min_coord, seg2.min_coord))
				max_ := i32(min(seg1.max_coord, seg2.max_coord))
				// Compute maximum coordinate difference or how much they
				// overlap
				len_ := max_ - min_
				if len_ >= len_threshold {
					// verbatim from FreeType:
					// "The score is the sum of two demerits indicating the
					//  `badness' of a fit, measured along the segments' main axis
					//  and orthogonal to it, respectively.
					//
					// - The less overlapping along the main axis, the worse it
					//   is, causing a larger demerit.
					//
					// - The nearer the orthogonal distance to a stem width, the
					//   better it is, causing a smaller demerit.  For simplicity,
					//   however, we only increase the demerit for values that
					//   exceed the largest stem width."
					// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2054>
					dist := pos2 - pos1
					dist_demerit := dist
					if max_width != 0 {
						// Distance demerits are based on multiples of max_width
						delta := (dist << 10) / max_width - (1 << 10)
						if delta > 10_000 {
							dist_demerit = MAX_SCORE
						} else if delta > 0 {
							dist_demerit = delta * delta / dist_score
						} else {
							dist_demerit = 0
						}
					}
					score := dist_demerit + len_score / len_
					if score < seg1.score {
						segments[ix1].score = score
						segments[ix1].link_ix = u16(ix2)
					}
					if score < seg2.score {
						segments[ix2].score = score
						segments[ix2].link_ix = u16(ix1)
					}
				}
			}
		}
	}
	// Now compute "serif" segments
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L2109>
	for ix1 in 0 ..< len(segments) {
		ix2 := segments[ix1].link_ix.? or_continue
		seg2_link := segments[ix2].link_ix
		if seg2_link != u16(ix1) {
			seg1 := &segments[ix1]
			seg1.link_ix = nil
			seg1.serif_ix = seg2_link
		}
	}
}

// Link segments to form stems and serifs for the CJK script group.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L848>
@(private = "file")
link_segments_cjk :: proc(outline: ^Outline, axis: ^Topo_Axis, scale: i32) {
	// Heuristic value to set up a minimum for overlapping
	len_threshold := derived_constant(outline.units_per_em, 8)
	dist_threshold := fixed_div(64 * 3, scale)
	// Compare each segment to the others.. O(n^2)
	segments := axis.segments[:]
	for ix1 in 0 ..< len(segments) {
		if segments[ix1].dir != axis.major_dir {
			continue
		}
		pos1 := i32(segments[ix1].pos)
		// Search for stems having opposite directions with seg1 to the
		// "left" of seg2
		for ix2 in 0 ..< len(segments) {
			seg1 := segments[ix1]
			seg2 := segments[ix2]
			if ix1 == ix2 || !direction_is_opposite(seg1.dir, seg2.dir) {
				continue
			}
			pos2 := i32(seg2.pos)
			dist := pos2 - pos1
			if dist < 0 {
				continue
			}
			// Compute distance between the segments
			// Note: the min/max functions chosen here are intentional
			min_ := i32(max(seg1.min_coord, seg2.min_coord))
			max_ := i32(min(seg1.max_coord, seg2.max_coord))
			// Compute maximum coordinate difference or how much they
			// overlap
			len_ := max_ - min_
			if len_ >= len_threshold {
				check_seg :: proc(seg: ^Segment, dist: i32, len_: i32) -> bool {
					// Some more magic heuristics...
					// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L896>
					return (dist * 8 < seg.score * 9) && (dist * 8 < seg.score * 7 || seg.len < len_)
				}
				if check_seg(&seg1, dist, len_) {
					seg := &segments[ix1]
					seg.score = dist
					seg.len = len_
					seg.link_ix = u16(ix2)
				}
				if check_seg(&seg2, dist, len_) {
					seg := &segments[ix2]
					seg.score = dist
					seg.len = len_
					seg.link_ix = u16(ix1)
				}
			}
		}
	}
	// Now compute "serif" segments
	// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afcjk.c#L917>
	for ix1 in 0 ..< len(segments) {
		seg1 := segments[ix1]
		if seg1.score >= dist_threshold {
			continue
		}
		link1_ptr := segment_link(&seg1, segments)
		if link1_ptr == nil {
			continue
		}
		link1 := link1_ptr^
		link1_ix := seg1.link_ix.? or_else 0 // `segment_link` found it
		if link1.link_ix != u16(ix1) || link1.pos <= seg1.pos {
			continue
		}
		for ix2 in 0 ..< len(segments) {
			seg2 := segments[ix2]
			if seg2.pos > seg1.pos || ix1 == ix2 {
				continue
			}
			link2_ptr := segment_link(&seg2, segments)
			if link2_ptr == nil {
				continue
			}
			link2 := link2_ptr^
			if link2.link_ix != u16(ix2) || link2.pos < link1.pos {
				continue
			}
			if seg1.pos == seg2.pos && link1.pos == link2.pos {
				continue
			}
			if seg2.score <= seg1.score || seg1.score * 4 <= seg2.score {
				continue
			}
			if seg1.len >= seg2.len * 3 {
				// Again, we definitely have a valid link2
				link2_ix := seg2.link_ix.? or_else 0
				for &seg in segments {
					link_ix := seg.link_ix
					if link_ix == u16(ix2) {
						seg.link_ix = nil
						seg.serif_ix = link1_ix
					} else if link_ix == link2_ix {
						seg.link_ix = nil
						seg.serif_ix = u16(ix1)
					}
				}
			} else {
				segments[ix1].link_ix = nil
				segments[link1_ix].link_ix = nil
				break
			}
		}
	}
	for ix1 in 0 ..< len(segments) {
		seg1 := segments[ix1]
		seg2_ptr := segment_link(&seg1, segments)
		if seg2_ptr == nil {
			continue
		}
		seg2 := seg2_ptr^
		if seg2.link_ix != u16(ix1) {
			segments[ix1].link_ix = nil
			if seg2.score < dist_threshold || seg1.score < seg2.score * 4 {
				segments[ix1].serif_ix = seg2.link_ix
			}
		}
	}
}

// Set the (u, v) values to font unit coords for each point depending
// on the axis dimension.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1562>
@(private = "file")
assign_point_uvs :: proc(outline: ^Outline, dim: Dimension) {
	if dim == .Horizontal {
		for &point in outline.points {
			point.u = point.fx
			point.v = point.fy
		}
	} else {
		for &point in outline.points {
			point.u = point.fy
			point.v = point.fx
		}
	}
}

// Build the set of segments for each contour.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1588>
@(private = "file")
build_segments :: proc(outline: ^Outline, axis: ^Topo_Axis) -> bool {
	flat_threshold := outline.units_per_em / 14
	clear(&axis.segments)
	major_dir := direction_normalize(axis.major_dir)
	segment_dir := major_dir
	points := outline.points[:]
	for contour in outline.contours {
		range := contour_range(contour)
		is_single_point_contour := range.end - range.start == 1
		point_ix := int(contour.first_ix)
		last_ix := contour_prev(contour, point_ix)
		state := SEGMENTS_STATE_DEFAULT
		prev_state := state
		prev_segment_ix: Maybe(int)
		segment_ix := 0
		// Check if we're starting on an edge and if so, find
		// the starting point
		if direction_is_same_axis(points[point_ix].out_dir, major_dir) &&
		   direction_is_same_axis(points[last_ix].out_dir, major_dir) {
			last_ix = point_ix
			for {
				point_ix = contour_prev(contour, point_ix)
				if !direction_is_same_axis(points[point_ix].out_dir, major_dir) {
					point_ix = contour_next(contour, point_ix)
					break
				}
				if point_ix == last_ix {
					break
				}
			}
		}
		last_ix = point_ix
		on_edge := false
		passed := false
		for {
			if on_edge {
				// Get min and max position
				point := points[point_ix]
				state.min_pos = min(state.min_pos, point.u)
				state.max_pos = max(state.max_pos, point.u)
				// Get min and max coordinate and flags
				v := point.v
				if v < state.min_coord {
					state.min_coord = v
					state.min_flags = point.flags
				}
				if v > state.max_coord {
					state.max_coord = v
					state.max_flags = point.flags
				}
				// Get min and max coord of on curve points
				if point_is_on_curve(&point) {
					state.min_on_coord = min(state.min_on_coord, point.v)
					state.max_on_coord = max(state.max_on_coord, point.v)
				}
				if point.out_dir != segment_dir || point_ix == last_ix {
					if ix, ok := prev_segment_ix.?;
					   ok && axis.segments[segment_ix].first_ix != axis.segments[ix].last_ix {
						prev_segment_ix = nil
					}
					if ix, ok := prev_segment_ix.?; ok {
						// The points are the same, so merge the segments
						prev_segment := &axis.segments[ix]
						if segment_last_point(prev_segment, points).in_dir == point.in_dir {
							// We have identical directions; unify segments
							// and update constraints
							state.min_pos = min(prev_state.min_pos, state.min_pos)
							state.max_pos = max(prev_state.max_pos, state.max_pos)
							if prev_state.min_coord < state.min_coord {
								state.min_coord = prev_state.min_coord
								state.min_flags = prev_state.min_flags
							}
							if prev_state.max_coord > state.max_coord {
								state.max_coord = prev_state.max_coord
								state.max_flags = prev_state.max_flags
							}
							state.min_on_coord = min(prev_state.min_on_coord, state.min_on_coord)
							state.max_on_coord = max(prev_state.max_on_coord, state.max_on_coord)
							prev_segment.last_ix = u16(point_ix)
							segments_state_apply_to_segment(&state, prev_segment, flat_threshold)
						} else {
							// We have different directions; use the
							// properties of the longer segment
							if abs(prev_state.max_coord - prev_state.min_coord) >
							   abs(state.max_coord - state.min_coord) {
								// Discard current segment
								prev_state.min_pos = min(prev_state.min_pos, state.min_pos)
								prev_state.max_pos = max(prev_state.max_pos, state.max_pos)
								prev_segment.last_ix = u16(point_ix)
								prev_segment.pos = compute_mid_pos(prev_state.min_pos, prev_state.max_pos)
								prev_segment.delta = compute_mid_delta(prev_state.min_pos, prev_state.max_pos)
							} else {
								// Discard previous segment
								state.min_pos = min(state.min_pos, prev_state.min_pos)
								state.max_pos = max(state.max_pos, prev_state.max_pos)
								segment := axis.segments[segment_ix]
								segment.last_ix = u16(point_ix)
								segments_state_apply_to_segment(&state, &segment, flat_threshold)
								axis.segments[ix] = segment
								prev_state = state
							}
						}
						pop(&axis.segments)
					} else {
						// The points are different signifying that we are
						// leaving an edge, so create a new segment
						segment := &axis.segments[segment_ix]
						segment.last_ix = u16(point_ix)
						segments_state_apply_to_segment(&state, segment, flat_threshold)
						prev_segment_ix = segment_ix
						prev_state = state
					}
					on_edge = false
				}
			}
			if point_ix == last_ix {
				if passed {
					break
				}
				passed = true
			}
			point := points[point_ix]
			if !on_edge && (direction_is_same_axis(point.out_dir, major_dir) || is_single_point_contour) {
				if len(axis.segments) > 1000 {
					clear(&axis.segments)
					return false
				}
				segment_ix = len(axis.segments)
				segment_dir = point.out_dir
				segment := Segment {
					dir      = segment_dir,
					first_ix = u16(point_ix),
					last_ix  = u16(point_ix),
					score    = MAX_SCORE,
				}
				state.min_pos = point.u
				state.max_pos = point.u
				state.min_coord = point.v
				state.max_coord = point.v
				state.min_flags = point.flags
				state.max_flags = point.flags
				if !point_is_on_curve(&point) {
					state.min_on_coord = MAX_SCORE
					state.max_on_coord = MIN_SCORE
				} else {
					state.min_on_coord = point.v
					state.max_on_coord = point.v
				}
				on_edge = true
				if is_single_point_contour {
					segment.pos = i16(state.min_pos)
					if !point_is_on_curve(&point) {
						segment.flags |= {.Round}
					}
					segment.min_coord = i16(point.v)
					segment.max_coord = i16(point.v)
					segment.height = 0
					on_edge = false
				}
				append(&axis.segments, segment)
			}
			point_ix = contour_next(contour, point_ix)
		}
	}
	return true
}

// Slightly increase the height of segments when it makes sense to better
// detect and ignore serifs.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1933>
@(private = "file")
adjust_segment_heights :: proc(outline: ^Outline, axis: ^Topo_Axis) {
	points := outline.points[:]
	for &segment in axis.segments {
		first := segment_first_point(&segment, points)
		last := segment_last_point(&segment, points)
		prev := &points[int(first.prev_ix)]
		next := &points[int(last.next_ix)]
		if first.v < last.v {
			if prev.v < first.v {
				segment_adjust_height(&segment, first.v, prev.v)
			}
			if next.v > last.v {
				segment_adjust_height(&segment, next.v, last.v)
			}
		} else {
			if prev.v > first.v {
				segment_adjust_height(&segment, prev.v, first.v)
			}
			if next.v < last.v {
				segment_adjust_height(&segment, last.v, next.v)
			}
		}
	}
}

// Capture current and previous state while computing segments.
//
// Values measured along a segment (point.v) are called "coordinates" and
// values orthogonal to it (point.u) are called "positions"
//
// The state before a segment's first point is `SEGMENTS_STATE_DEFAULT`, not the
// zero value.
@(private)
Segments_State :: struct {
	min_pos:      i32,
	max_pos:      i32,
	min_coord:    i32,
	max_coord:    i32,
	min_flags:    read_fonts.Point_Flags,
	max_flags:    read_fonts.Point_Flags,
	min_on_coord: i32,
	max_on_coord: i32,
}

// The state before a segment's first point.
// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L1598>
@(private)
SEGMENTS_STATE_DEFAULT :: Segments_State {
	min_pos      = MAX_SCORE,
	max_pos      = MIN_SCORE,
	min_coord    = MAX_SCORE,
	max_coord    = MIN_SCORE,
	min_on_coord = MAX_SCORE,
	max_on_coord = MIN_SCORE,
}

@(private)
segments_state_apply_to_segment :: proc(self: ^Segments_State, segment: ^Segment, flat_threshold: i32) {
	segment.pos = compute_mid_pos(self.min_pos, self.max_pos)
	segment.delta = compute_mid_delta(self.min_pos, self.max_pos)
	// A segment is round if either end point is a
	// control and the length of the on points in
	// between fits within a heuristic limit.
	if (.On_Curve not_in self.min_flags || .On_Curve not_in self.max_flags) &&
	   (self.max_on_coord - self.min_on_coord) < flat_threshold {
		segment.flags |= {.Round}
	}
	segment.min_coord = i16(self.min_coord)
	segment.max_coord = i16(self.max_coord)
	segment.height = i16(self.max_coord - self.min_coord)
}

// Compute the mid position between two values, using wrapping arithmetic.
@(private)
compute_mid_pos :: proc(min_: i32, max_: i32) -> i16 {
	return i16((min_ + max_) >> 1)
}

// Compute the mid delta between two values, using wrapping arithmetic.
@(private)
compute_mid_delta :: proc(min_: i32, max_: i32) -> i16 {
	return i16((max_ - min_) >> 1)
}
