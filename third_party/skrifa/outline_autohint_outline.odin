package mln_third_party_skrifa

import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Hinting directions.
//
// The values are such that `dir1 + dir2 == 0` when the directions are opposite.
// The zero value is none of them: "no direction" is `.None`.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L45>
Direction :: enum i8 {
	// Undetermined direction.
	None  = 4,
	// Toward the right.
	Right = 1,
	// Toward the left.
	Left  = -1,
	// Toward the top.
	Up    = 2,
	// Toward the bottom.
	Down  = -2,
}

// Computes a direction from a vector.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L751>
direction_make :: proc(dx, dy: i32) -> Direction {
	dir: Direction
	long_arm, short_arm: i32
	if dy >= dx {
		if dy >= -dx {
			dir, long_arm, short_arm = .Up, dy, dx
		} else {
			dir, long_arm, short_arm = .Left, -dx, dy
		}
	} else if dy >= -dx {
		dir, long_arm, short_arm = .Right, dx, dy
	} else {
		dir, long_arm, short_arm = .Down, -dy, dx
	}
	// Return no direction if arm lengths do not differ enough.
	// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L789>
	if long_arm <= 14 * abs(short_arm) {
		return .None
	}
	return dir
}

direction_is_opposite :: proc(self, other: Direction) -> bool {
	return i8(self) + i8(other) == 0
}

direction_is_same_axis :: proc(self, other: Direction) -> bool {
	return abs(i8(self)) == abs(i8(other))
}

@(private)
direction_normalize :: proc(self: Direction) -> Direction {
	// FreeType uses absolute value for this.
	#partial switch self {
	case .Left:
		return .Right
	case .Down:
		return .Up
	}
	return self
}

// The overall orientation of an outline.
@(private)
Orientation :: enum u8 {
	Clockwise,
	Counter_Clockwise,
}

// Outline point with a lot of context for hinting. Start from `POINT_DEFAULT`,
// not from the zero value.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L239>
@(private)
Point :: struct {
	// Describes the type and hinting state of the point.
	flags:   read_fonts.Point_Flags,
	// X coordinate in font units.
	fx:      i32,
	// Y coordinate in font units.
	fy:      i32,
	// Scaled X coordinate.
	ox:      i32,
	// Scaled Y coordinate.
	oy:      i32,
	// Hinted X coordinate.
	x:       i32,
	// Hinted Y coordinate.
	y:       i32,
	// Direction of inwards vector.
	in_dir:  Direction,
	// Direction of outwards vector.
	out_dir: Direction,
	// Context dependent coordinate.
	u:       i32,
	// Context dependent coordinate.
	v:       i32,
	// Index of next point in contour.
	next_ix: u16,
	// Index of previous point in contour.
	prev_ix: u16,
}

// A point at the origin, without directions.
@(private)
POINT_DEFAULT :: Point {
	in_dir  = .None,
	out_dir = .None,
}

@(private)
point_is_on_curve :: proc(self: ^Point) -> bool {
	return .On_Curve in self.flags
}

// The point as path conversion reads it, which is a position and a flag.
@(private = "file")
point_as_contour_point :: proc(self: ^Point) -> (font_types.Point(font_types.F26_Dot6), read_fonts.Point_Flags) {
	return {font_types.F26_Dot6(self.x), font_types.F26_Dot6(self.y)}, self.flags
}

// How many points and contours an `Outline` reserves, as FreeType does.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.h#L332>
@(private = "file")
OUTLINE_MAX_INLINE_POINTS :: 96
@(private = "file")
OUTLINE_MAX_INLINE_CONTOURS :: 8

// An outline analyzed for hinting.
//
// It is an `Unscaled_Outline_Sink`: draw into `&outline.unscaled_outline_sink`.
// Make one with `outline_default`, destroy it with `outline_destroy`.
@(private)
Outline :: struct {
	unscaled_outline_sink: read_fonts.Unscaled_Outline_Sink,
	units_per_em:          i32,
	orientation:           Maybe(Orientation),
	points:                [dynamic]Point, // Owned.
	contours:              [dynamic]Contour, // Owned.
	advance:               i32,
}

// An empty outline, which allocates from `allocator`; free with
// `outline_destroy`.
@(private)
outline_default :: proc(allocator := context.allocator) -> Outline {
	return {
		unscaled_outline_sink = {vtable = &outline_vtable},
		points = make([dynamic]Point, 0, OUTLINE_MAX_INLINE_POINTS, allocator),
		contours = make([dynamic]Contour, 0, OUTLINE_MAX_INLINE_CONTOURS, allocator),
	}
}

// Frees the points and the contours.
@(private)
outline_destroy :: proc(self: ^Outline) {
	delete(self.points)
	delete(self.contours)
	self^ = {}
}

// Empties the outline for a glyph's points in font units. The caller draws
// them into its `unscaled_outline_sink`, sets `advance`, and ends with
// `outline_analyze_and_validate`.
@(private)
outline_reset :: proc(self: ^Outline, units_per_em: i32) {
	outline_clear(self)
	self.units_per_em = units_per_em
}

// Prepares the outline drawn since `outline_reset` for hinting.
@(private)
outline_analyze_and_validate :: proc(self: ^Outline, gid: font_types.Glyph_Id, quirks: Quirks_Mode) -> Draw_Error {
	if len(self.points) > read_fonts.MAX_OUTLINE_POINTS || len(self.contours) > read_fonts.MAX_OUTLINE_POINTS {
		return Draw_Error_Too_Many_Points(gid)
	}
	// Heuristic value
	near_limit := 20 * self.units_per_em / 2048
	// The steps below index a contour's points unchecked. Every contour holds
	// the points it names, since `outline_end_contour` drops an empty one and
	// the count is checked above.
	outline_link_points(self)
	outline_mark_near_points(self, near_limit)
	outline_compute_directions(self, near_limit)
	outline_simplify_topology(self)
	outline_check_remaining_weak_points(self, is_corner_flat_aot if quirks == .Aot else is_corner_flat_jit)
	outline_compute_orientation(self)
	return nil
}

// Applies dimension specific scaling factors and deltas to each
// point in the outline.
@(private)
outline_scale :: proc(self: ^Outline, scale: ^Scale) {
	for &point in self.points {
		x := fixed_mul(point.fx, scale.x_scale) + scale.x_delta
		y := fixed_mul(point.fy, scale.y_scale) + scale.y_delta
		point.ox = x
		point.x = x
		point.oy = y
		point.y = y
	}
}

@(private)
outline_clear :: proc(self: ^Outline) {
	self.units_per_em = 0
	clear(&self.points)
	clear(&self.contours)
	self.advance = 0
}

// Draws the hinted points into `pen`, converted from 26.6 to pixels.
@(private)
outline_to_path :: proc(self: ^Outline, style: Path_Style, pen: ^read_fonts.Path_Sink) -> Draw_Error {
	for contour in self.contours {
		points := outline_contour_points(self, contour) or_continue
		if !read_fonts.contour_to_path(
			points,
			point_as_contour_point,
			path_contour_start_from_path_style(style),
			pen,
		) {
			return Draw_Error_Malformed{}
		}
	}
	return nil
}

// The points of `contour`, `ok = false` if the outline does not hold them all.
@(private)
outline_contour_points :: proc(self: ^Outline, contour: Contour) -> (points: []Point, ok: bool) {
	range := contour_range(contour)
	if range.start > range.end || range.end > len(self.points) {
		return nil, false
	}
	return self.points[range.start:range.end], true
}

// Sets next and previous indices for each point.
@(private = "file")
outline_link_points :: proc(self: ^Outline) {
	for contour in self.contours {
		points := outline_contour_points(self, contour) or_continue
		first_ix := int(contour.first_ix)
		prev_ix := contour.last_ix
		for &point, i in points {
			ix := u16(i + first_ix)
			point.prev_ix = prev_ix
			prev_ix = ix
			// Wraps only for the last point in an outline, and is patched up by
			// the line below that sets the last point's next_ix to the
			// first_ix.
			point.next_ix = ix + 1
		}
		points[len(points) - 1].next_ix = u16(first_ix)
	}
}

// Computes the near flag for each contour.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1017>
@(private = "file")
outline_mark_near_points :: proc(self: ^Outline, near_limit: i32) {
	points := self.points[:]
	for contour in self.contours {
		prev_ix := int(contour.last_ix)
		range := contour_range(contour)
		for ix in range.start ..< range.end {
			point := points[ix]
			prev := &points[prev_ix]
			// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1017>
			out_x := point.fx - prev.fx
			out_y := point.fy - prev.fy
			if abs(out_x) + abs(out_y) < near_limit {
				prev.flags |= {.Near}
			}
			prev_ix = ix
		}
	}
}

// Compute directions of in and out vectors.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1064>
@(private = "file")
outline_compute_directions :: proc(self: ^Outline, near_limit: i32) {
	near_limit2 := 2 * near_limit - 1
	points := self.points[:]
	for contour in self.contours {
		// Walk backward to find the first non-near point.
		first_ix := int(contour.first_ix)
		ix := first_ix
		prev_ix := contour_prev(contour, first_ix)
		near := points[first_ix]
		for prev_ix != first_ix {
			prev := points[prev_ix]
			near_x := near.fx - prev.fx
			near_y := near.fy - prev.fy
			// <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1102>
			if abs(near_x) + abs(near_y) >= near_limit2 {
				break
			}
			near = prev
			ix = prev_ix
			prev_ix = contour_prev(contour, prev_ix)
		}
		first_ix = ix
		// Abuse u and v fields to store deltas to the next and previous
		// non-near points, respectively.
		first := &points[first_ix]
		first.u = i32(first_ix)
		first.v = i32(first_ix)
		next_ix := first_ix
		ix = first_ix
		// Now loop over all points in the contour to compute in and
		// out directions
		out_x, out_y: i32
		for {
			point_ix := next_ix
			next_ix = contour_next(contour, point_ix)
			point := points[point_ix]
			next := &points[next_ix]
			// Accumulate the deltas until we surpass near_limit
			out_x += next.fx - point.fx
			out_y += next.fy - point.fy
			if abs(out_x) + abs(out_y) < near_limit {
				next.flags |= {.Weak_Interpolation}
				// The original code is a do-while loop, so make
				// sure we keep this condition before the continue
				if next_ix == first_ix {
					break
				}
				continue
			}
			out_dir := direction_make(out_x, out_y)
			next.in_dir = out_dir
			next.v = i32(ix)
			cur := &points[ix]
			cur.u = i32(next_ix)
			cur.out_dir = out_dir
			// Adjust directions for all intermediate points
			inter_ix := contour_next(contour, ix)
			for inter_ix != next_ix {
				inter := &points[inter_ix]
				inter.in_dir = out_dir
				inter.out_dir = out_dir
				inter_ix = contour_next(contour, inter_ix)
			}
			ix = next_ix
			points[ix].u = i32(first_ix)
			points[first_ix].v = i32(ix)
			out_x = 0
			out_y = 0
			if next_ix == first_ix {
				break
			}
		}
	}
}

// Simplify so that we can identify local extrema more reliably.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1181>
@(private = "file")
outline_simplify_topology :: proc(self: ^Outline) {
	points := self.points[:]
	for i in 0 ..< len(points) {
		point := points[i]
		if .Weak_Interpolation in point.flags {
			continue
		}
		if point.in_dir == .None && point.out_dir == .None {
			u_index := int(point.u)
			v_index := int(point.v)
			next_u := points[u_index]
			prev_v := points[v_index]
			in_x := point.fx - prev_v.fx
			in_y := point.fy - prev_v.fy
			out_x := next_u.fx - point.fx
			out_y := next_u.fy - point.fy
			if (in_x ~ out_x) >= 0 && (in_y ~ out_y) >= 0 {
				// Both vectors point into the same quadrant
				points[i].flags |= {.Weak_Interpolation}
				points[v_index].u = i32(u_index)
				points[u_index].v = i32(v_index)
			}
		}
	}
}

// Check for remaining weak points.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/afhints.c#L1226>
@(private = "file")
outline_check_remaining_weak_points :: proc(
	self: ^Outline,
	is_corner_flat: proc(in_x, in_y, out_x, out_y: i32) -> bool,
) {
	points := self.points[:]
	for i in 0 ..< len(points) {
		point := points[i]
		make_weak := false
		if .Weak_Interpolation in point.flags {
			// Already weak
			continue
		}
		if .On_Curve not_in point.flags {
			// Control points are always weak
			make_weak = true
		} else if point.out_dir == point.in_dir {
			if point.out_dir != .None {
				// Point lies on a vertical or horizontal segment but
				// not at start or end
				make_weak = true
			} else {
				u_index := int(point.u)
				v_index := int(point.v)
				next_u := points[u_index]
				prev_v := points[v_index]
				if is_corner_flat(
					point.fx - prev_v.fx,
					point.fy - prev_v.fy,
					next_u.fx - point.fx,
					next_u.fy - point.fy,
				) {
					// One of the vectors is more dominant
					make_weak = true
					points[v_index].u = i32(u_index)
					points[u_index].v = i32(v_index)
				}
			}
		} else if direction_is_opposite(point.in_dir, point.out_dir) {
			// Point forms a "spike"
			make_weak = true
		}
		if make_weak {
			points[i].flags |= {.Weak_Interpolation}
		}
	}
}

// Computes the overall winding order of the outline.
//
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/base/ftoutln.c#L1049>
@(private = "file")
outline_compute_orientation :: proc(self: ^Outline) {
	self.orientation = nil
	points := self.points[:]
	if len(points) == 0 {
		return
	}
	area: i64
	for contour in self.contours {
		last_ix := int(contour.last_ix)
		first_ix := int(contour.first_ix)
		prev_x, prev_y := i64(points[last_ix].fx), i64(points[last_ix].fy)
		for point in points[first_ix:last_ix + 1] {
			x, y := i64(point.fx), i64(point.fy)
			area += (y - prev_y) * (x + prev_x)
			prev_x, prev_y = x, y
		}
	}
	if area < 0 {
		self.orientation = .Counter_Clockwise
	} else if area > 0 {
		self.orientation = .Clockwise
	}
}

// Offline or "ahead of time" version from ttfautohint.
@(private = "file")
is_corner_flat_aot :: proc(in_x, in_y, out_x, out_y: i32) -> bool {
	d_in := abs(in_x) + abs(in_y)
	d_out := abs(out_x) + abs(out_y)
	d_corner := abs(in_x + out_x) + abs(in_y + out_y)
	return (d_in + d_out - d_corner) < (d_corner >> 4)
}

// Runtime or "just in time" hinted version from FT.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/base/ftcalc.c#L1026>
@(private = "file")
is_corner_flat_jit :: proc(in_x, in_y, out_x, out_y: i32) -> bool {
	hypot :: proc(x, y: i32) -> i32 {
		ax := abs(x)
		ay := abs(y)
		if ax > ay {
			return ax + ((3 * ay) >> 3)
		}
		return ay + ((3 * ax) >> 3)
	}
	ax := in_x + out_x
	ay := in_y + out_y
	d_in := hypot(in_x, in_y)
	d_out := hypot(out_x, out_y)
	d_hypot := hypot(ax, ay)
	return (d_in + d_out - d_hypot) < (d_hypot >> 4)
}

// The points of one contour, by index into `Outline.points`.
@(private)
Contour :: struct {
	first_ix: u16,
	last_ix:  u16,
}

@(private)
contour_next :: proc(self: Contour, index: int) -> int {
	return int(self.first_ix) if index >= int(self.last_ix) else index + 1
}

@(private)
contour_prev :: proc(self: Contour, index: int) -> int {
	return int(self.last_ix) if index <= int(self.first_ix) else index - 1
}

@(private)
contour_range :: proc(self: Contour) -> support.Range(int) {
	return {int(self.first_ix), int(self.last_ix) + 1}
}

@(private = "file", rodata)
outline_vtable := read_fonts.Unscaled_Outline_Sink_VTable {
	start_contour = outline_start_contour,
	point         = outline_point,
	end_contour   = outline_end_contour,
}

@(private = "file")
outline_start_contour :: proc(sink: ^read_fonts.Unscaled_Outline_Sink) {
	self := container_of(sink, Outline, "unscaled_outline_sink")
	// The contour is empty until its first point arrives; one that ends
	// still empty is dropped again.
	ix := u16(len(self.points))
	append(&self.contours, Contour{first_ix = ix, last_ix = ix})
}

@(private = "file")
outline_point :: proc(sink: ^read_fonts.Unscaled_Outline_Sink, x, y: i32, flags: read_fonts.Point_Flags) {
	self := container_of(sink, Outline, "unscaled_outline_sink")
	// Indices are sixteen bits; a glyph with more points than that fails
	// the point count check once it is filled.
	ix := u16(len(self.points))
	if len(self.contours) > 0 {
		contour := &self.contours[len(self.contours) - 1]
		// The first point of a contour is already its range.
		if contour.first_ix != ix {
			contour.last_ix = ix
		}
	} else {
		// A point outside any contour starts one.
		append(&self.contours, Contour{first_ix = ix, last_ix = ix})
	}
	point := POINT_DEFAULT
	point.flags = flags
	point.fx = clamp_coord(x)
	point.fy = clamp_coord(y)
	append(&self.points, point)
}

@(private = "file")
outline_end_contour :: proc(sink: ^read_fonts.Unscaled_Outline_Sink) {
	self := container_of(sink, Outline, "unscaled_outline_sink")
	if len(self.contours) > 0 && int(self.contours[len(self.contours) - 1].first_ix) == len(self.points) {
		pop(&self.contours)
	}
}
