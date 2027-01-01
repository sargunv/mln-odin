package mln_builtins

import mln_style "mln:style"
import "mln:support"

// The coordinate, rounded, at which the line from `a0` to `a1` on one axis
// meets `edge` on the other, along which it goes from `b0` to `b1`.
@(private = "file", require_results)
intersect :: proc(a0, a1, edge, b0, b1: i16) -> i16 {
	t := (f32(edge) - f32(b0)) / (f32(b1) - f32(b0))
	return support.saturating_cast(i16, support.round(f32(a0) + (f32(a1) - f32(a0)) * t))
}

// Cuts `segment` where it leaves the side of the line at `edge` where `inside`
// holds, with `cut` giving the point where it crosses that line. False if the
// segment is entirely outside.
//
// `inside` and `cut` get `edge` first.
@(private = "file", require_results)
clip_segment :: proc(
	segment: ^[2]mln_style.Geometry_Coordinate,
	edge: i16,
	$inside: proc(edge: i16, p: mln_style.Geometry_Coordinate) -> bool,
	$cut: proc(edge: i16, p0, p1: mln_style.Geometry_Coordinate) -> mln_style.Geometry_Coordinate,
) -> bool {
	p0, p1 := segment[0], segment[1]
	p0_inside, p1_inside := inside(edge, p0), inside(edge, p1)
	switch {
	case !p0_inside && !p1_inside:
		return false
	case !p0_inside:
		segment[0] = cut(edge, p0, p1)
	case !p1_inside:
		segment[1] = cut(edge, p0, p1)
	}
	return true
}

// Clips one segment to a half-open box. A crossing may end on either
// side, but a segment along the upper bound belongs to the next box
// unless `include_bottom` keeps segments lying on `y2` (for tiles along
// the south edge of the world, which have no tile below). Not ok if the segment
// is entirely outside.
@(private, require_results)
clip_to_box :: proc(
	segment: [2]mln_style.Geometry_Coordinate,
	x1, y1, x2, y2: i16,
	include_bottom: bool,
) -> (
	clipped: [2]mln_style.Geometry_Coordinate,
	ok: bool,
) {
	at_x :: proc(x: i16, p0, p1: mln_style.Geometry_Coordinate) -> mln_style.Geometry_Coordinate {
		return {x, intersect(p0.y, p1.y, x, p0.x, p1.x)}
	}
	at_y :: proc(y: i16, p0, p1: mln_style.Geometry_Coordinate) -> mln_style.Geometry_Coordinate {
		return {intersect(p0.x, p1.x, y, p0.y, p1.y), y}
	}
	right_of :: proc(x1: i16, p: mln_style.Geometry_Coordinate) -> bool {return p.x >= x1}
	below :: proc(y1: i16, p: mln_style.Geometry_Coordinate) -> bool {return p.y >= y1}
	left_of :: proc(x2: i16, p: mln_style.Geometry_Coordinate) -> bool {return p.x < x2}
	above :: proc(y2: i16, p: mln_style.Geometry_Coordinate) -> bool {return p.y < y2}
	above_or_on :: proc(y2: i16, p: mln_style.Geometry_Coordinate) -> bool {return p.y <= y2}

	segment := segment
	if !clip_segment(&segment, x1, right_of, at_x) ||
	   !clip_segment(&segment, y1, below, at_y) ||
	   !clip_segment(&segment, x2, left_of, at_x) {
		return {}, false
	}
	if include_bottom {
		clip_segment(&segment, y2, above_or_on, at_y) or_return
	} else {
		clip_segment(&segment, y2, above, at_y) or_return
	}
	return segment, true
}

// Lines that `clip_lines` made, one after the other. Loop with `for line in
// clipped_lines_next(&clipped)`.
@(private)
Clipped_Lines :: struct {
	points: [dynamic]mln_style.Geometry_Coordinate, // Owned.
	// Where each line ends in `points`.
	ends:   [dynamic]int, // Owned.
	// The index of the next line.
	next:   int,
}

// The next line. Borrowed: valid while the lines live.
@(private)
clipped_lines_next :: proc(self: ^Clipped_Lines) -> (line: []mln_style.Geometry_Coordinate, ok: bool) {
	if self.next >= len(self.ends) {
		return nil, false
	}
	start := self.ends[self.next - 1] if self.next > 0 else 0
	end := self.ends[self.next]
	self.next += 1
	return self.points[start:end], true
}

// Clips `lines` to the box `[x1, x2) × [y1, y2)`. A segment that crosses
// the box is cut where it meets an edge, so it can end on `x2` or `y2`.
// Consecutive clipped segments that meet are joined into one line, also
// across the input lines. Returns memory from `allocator`, temp memory by default.
@(private, require_results)
clip_lines :: proc(
	lines: ^mln_style.Tile_Feature_Geometry_Collection,
	x1, y1, x2, y2: i16,
	allocator := context.temp_allocator,
) -> Clipped_Lines {
	clipped := Clipped_Lines {
		points = make([dynamic]mln_style.Geometry_Coordinate, allocator),
		ends   = make([dynamic]int, allocator),
	}
	for line in lines.rings {
		for i in 1 ..< len(line) {
			segment := clip_to_box({line[i - 1], line[i]}, x1, y1, x2, y2, false) or_continue
			if count := len(clipped.ends); count > 0 && clipped.points[len(clipped.points) - 1] == segment[0] {
				append(&clipped.points, segment[1])
				clipped.ends[count - 1] = len(clipped.points)
				continue
			}
			append(&clipped.points, segment[0], segment[1])
			append(&clipped.ends, len(clipped.points))
		}
	}
	return clipped
}
