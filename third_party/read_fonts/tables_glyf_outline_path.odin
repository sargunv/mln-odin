package mln_third_party_read_fonts

// Turning a loaded outline into path commands.

import font_types "mln:third_party/font_types"

// Where a contour starts when its first point is off-curve.
//
// A `glyf` point stream does not say where such a contour begins, and the major
// implementations disagree, so a caller matching one of them has to say which.
// The zero value is `.Scan_Backward`.
Path_Contour_Start :: enum u8 {
	// For a quadratic off-curve start, use the last point if it is on-curve,
	// and the midpoint between it and the first otherwise.
	//
	// What FreeType and HarfBuzz do.
	Scan_Backward,
	// For a quadratic off-curve start, use the second point if it is
	// on-curve, and the midpoint between it and the first otherwise.
	//
	// What HarfBuzz used to do, kept for compatibility purposes.
	Scan_Forward,
}

// Converts an outline given as points, flags and contour end points into
// path commands, and calls `sink` for each.
//
// Points may have any coordinate type; the sink is always called with `f32`.
//
// Returns `false` where the points do not describe a path: a contour whose
// points run off the end, a quadratic or cubic missing the points it needs,
// or one flag per point missing. Whatever was drawn before that is already on
// the sink, so a caller that cannot use half a glyph discards its own work
// rather than asking for it back.
//
// Roughly [`FT_Outline_Decompose`](https://freetype.org/freetype2/docs/reference/ft2-outline_processing.html#ft_outline_decompose).
// See `contour_to_path` for one contour of points held in some other shape.
@(require_results)
outline_to_path :: proc(
	points: []font_types.Point($C),
	flags: []Point_Flags,
	contours: []u16,
	start: Path_Contour_Start,
	sink: ^Path_Sink,
) -> bool {
	if len(flags) != len(points) {
		return false
	}
	Slices :: struct {
		points: []font_types.Point(C),
		flags:  []Point_Flags,
	}
	base := 0
	for end in contours {
		end := int(end)
		if end < base || end >= len(points) {
			return false
		}
		slices := Slices{points[base:end + 1], flags[base:end + 1]}
		if !walk_contour(len(slices.points), proc(ix: int, slices: ^Slices) -> Contour_Point(C) {
				return contour_point_make(slices.points[ix], slices.flags[ix])
			}, start, sink, &slices) {
			return false
		}
		base = end + 1
	}
	return true
}

// Converts one contour into path commands, taking its points from a slice of
// anything `to_point` can read them out of.
//
// For outlines held in some shape other than parallel point and flag arrays —
// an autohinter's points, say, which carry more per point than these do.
//
// Returns `false` on the same terms as `outline_to_path`, and leaves what it
// drew on the sink.
//
// `to_point` gets only the point, so a caller that needs more than that carries
// it in `T`.
@(require_results)
contour_to_path :: proc(
	points: []$T,
	to_point: proc(p: ^T) -> (font_types.Point($C), Point_Flags),
	start: Path_Contour_Start,
	sink: ^Path_Sink,
) -> bool {
	Env :: struct {
		points:   []T,
		to_point: proc(p: ^T) -> (font_types.Point(C), Point_Flags),
	}
	env := Env{points, to_point}
	return walk_contour(len(points), proc(ix: int, env: ^Env) -> Contour_Point(C) {
			point, flags := env.to_point(&env.points[ix])
			return contour_point_make(point, flags)
		}, start, sink, &env)
}

// Emits one contour, reading its points by index.
//
// Indexing rather than iterating is what keeps this to one loop: finding the
// start may consult the last point or the second, and the walk that follows
// is a rotation of the contour, which an iterator cannot express without
// stashing the points it had to skip.
//
// `point` reads the point at an index from `data`.
@(private = "file")
walk_contour :: proc(
	len_: int,
	point: proc(ix: int, data: $D) -> Contour_Point($C),
	start: Path_Contour_Start,
	sink: ^Path_Sink,
	data: D,
) -> bool {
	if len_ == 0 {
		return true
	}
	first := point(0, data)
	// Where to begin, then `count` points from `base`, wrapping. Every case
	// below is one of those; the forward ones are rotations.
	start_point: Contour_Point(C)
	base, count: int
	if .On_Curve in first.flags {
		// Already on-curve, so start there and do not emit it again.
		start_point, base, count = first, 1, len_ - 1
	} else if point_flags_is_off_curve_cubic(first.flags) {
		last := point(len_ - 1, data)
		if .On_Curve in last.flags {
			start_point, base, count = last, 0, len_ - 1
		} else if point_flags_is_off_curve_cubic(last.flags) {
			// ISO OFF treats the first point as the first cubic control,
			// including contours consisting entirely of cubic controls.
			start_point, base, count = contour_point_midpoint(last, first), 0, len_
		} else {
			return false
		}
	} else {
		switch start {
		case .Scan_Backward:
			last := point(len_ - 1, data)
			if .On_Curve in last.flags {
				// Start at the last point, and leave it out of the walk.
				start_point, base, count = last, 0, len_ - 1
			} else if point_flags_is_off_curve_quad(last.flags) {
				start_point, base, count = contour_point_midpoint(last, first), 0, len_
			} else {
				return false
			}
		case .Scan_Forward:
			if len_ < 2 {
				// A single off-curve point is not a contour.
				return true
			}
			second := point(1, data)
			if .On_Curve in second.flags {
				start_point, base, count = second, 2, len_
			} else if point_flags_is_off_curve_quad(second.flags) {
				start_point, base, count = contour_point_midpoint(first, second), 1, len_
			} else {
				return false
			}
		}
	}
	start_f32 := contour_point_f32(start_point)
	path_sink_move_to(sink, start_f32.x, start_f32.y)
	state: Pending_State(C)
	// The walk runs off the end at most once, so it is two straight runs
	// rather than one indexed modulo `len_`.
	wrapped := max(base + count - len_, 0)
	for ix in base ..< base + count - wrapped {
		if !pending_state_emit(&state, point(ix, data), sink) {
			return false
		}
	}
	for ix in 0 ..< wrapped {
		if !pending_state_emit(&state, point(ix, data), sink) {
			return false
		}
	}
	return pending_state_finish(state, start_point, sink)
}

// A point and its flag, which is all path conversion reads.
@(private = "file")
Contour_Point :: struct($C: typeid) {
	x:     C,
	y:     C,
	flags: Point_Flags,
}

@(private = "file")
contour_point_make :: #force_inline proc(point: font_types.Point($C), flags: Point_Flags) -> Contour_Point(C) {
	return {x = point.x, y = point.y, flags = flags}
}

@(private = "file")
contour_point_f32 :: #force_inline proc(self: Contour_Point($C)) -> font_types.Point(f32) {
	return {point_coord_to_f32(self.x), point_coord_to_f32(self.y)}
}

@(private = "file")
contour_point_midpoint :: #force_inline proc(self, other: Contour_Point($C)) -> Contour_Point(C) {
	return {x = point_coord_midpoint(self.x, other.x), y = point_coord_midpoint(self.y, other.y), flags = other.flags}
}

// Off-curve points seen but not yet emitted, since a curve cannot be drawn
// until the point that ends it arrives. nil if there are none.
@(private = "file")
Pending_State :: union($C: typeid) {
	Pending_Quad(C),
	Pending_Cubic(C),
	Pending_Two_Cubics(C),
}

@(private = "file")
Pending_Quad :: struct($C: typeid) {
	point: Contour_Point(C),
}

@(private = "file")
Pending_Cubic :: struct($C: typeid) {
	point: Contour_Point(C),
}

@(private = "file")
Pending_Two_Cubics :: struct($C: typeid) {
	cubic0: Contour_Point(C),
	cubic1: Contour_Point(C),
}

@(private = "file")
pending_state_emit :: #force_inline proc(self: ^Pending_State($C), point: Contour_Point(C), sink: ^Path_Sink) -> bool {
	flags := point.flags
	switch state in self^ {
	case nil:
		if point_flags_is_off_curve_quad(flags) {
			self^ = Pending_Quad(C){point}
		} else if point_flags_is_off_curve_cubic(flags) {
			self^ = Pending_Cubic(C){point}
		} else {
			p := contour_point_f32(point)
			path_sink_line_to(sink, p.x, p.y)
		}
	case Pending_Quad(C):
		quad := state.point
		if point_flags_is_off_curve_quad(flags) {
			// Two quads in a row imply an on-curve point between them.
			c0 := contour_point_f32(quad)
			p := contour_point_f32(contour_point_midpoint(quad, point))
			path_sink_quad_to(sink, c0.x, c0.y, p.x, p.y)
			self^ = Pending_Quad(C){point}
		} else if point_flags_is_off_curve_cubic(flags) {
			return false
		} else {
			c0 := contour_point_f32(quad)
			p := contour_point_f32(point)
			path_sink_quad_to(sink, c0.x, c0.y, p.x, p.y)
			self^ = nil
		}
	case Pending_Cubic(C):
		if !point_flags_is_off_curve_cubic(flags) {
			return false
		}
		self^ = Pending_Two_Cubics(C){state.point, point}
	case Pending_Two_Cubics(C):
		cubic0, cubic1 := state.cubic0, state.cubic1
		if point_flags_is_off_curve_quad(flags) {
			return false
		}
		if point_flags_is_off_curve_cubic(flags) {
			// Three cubics in a row imply an on-curve point too.
			c0 := contour_point_f32(cubic0)
			c1 := contour_point_f32(cubic1)
			p := contour_point_f32(contour_point_midpoint(cubic1, point))
			path_sink_curve_to(sink, c0.x, c0.y, c1.x, c1.y, p.x, p.y)
			self^ = Pending_Cubic(C){point}
		} else {
			c0 := contour_point_f32(cubic0)
			c1 := contour_point_f32(cubic1)
			p := contour_point_f32(point)
			path_sink_curve_to(sink, c0.x, c0.y, c1.x, c1.y, p.x, p.y)
			self^ = nil
		}
	}
	return true
}

@(private = "file")
pending_state_finish :: proc(self: Pending_State($C), start_point: Contour_Point(C), sink: ^Path_Sink) -> bool {
	self := self
	start_point := start_point
	if self != nil {
		// A contour always ends on an explicit on-curve point.
		start_point.flags = {.On_Curve}
		if !pending_state_emit(&self, start_point, sink) {
			return false
		}
	}
	path_sink_close(sink)
	return true
}
