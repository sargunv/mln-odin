package mln_builtins

import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Where a symbol is placed: a point, and for a label along a line, the
// line's angle there and the index of the segment the point is on.
// derive(Wire)
@(private)
Anchor :: struct {
	point:   [2]f32,
	angle:   f32,
	segment: Maybe(int),
}

// The segments of `line`, as their start and end points:
// `it := segments(line); for a, b in segments_next(&it)`.
@(private)
segments :: proc(line: []mln_style.Geometry_Coordinate) -> Segments_Iter {
	return {line = line}
}

// The cursor that `segments` returns.
@(private)
Segments_Iter :: struct {
	line:  []mln_style.Geometry_Coordinate, // Borrowed: valid while the caller's line is.
	// The vertex that starts the next segment.
	index: int,
}

@(private)
segments_next :: proc(it: ^Segments_Iter) -> (a, b: [2]f32, ok: bool) {
	if it.index + 1 >= len(it.line) {
		return
	}
	i := it.index
	it.index += 1
	return ([2]f32)(it.line[i]), ([2]f32)(it.line[i + 1]), true
}

// The length of `line`.
@(private, require_results)
anchor_line_length :: proc(line: []mln_style.Geometry_Coordinate) -> f32 {
	length := f32(-0.0) // The sum of no segments.
	it := segments(line)
	for a, b in segments_next(&it) {
		length += linalg.distance(a, b)
	}
	return length
}

// Walks back along `line` from `point`, which is on the segment that starts
// at vertex `segment`, to the first vertex at least `distance` back.
// Returns that vertex's index and its distance from `point` along the line,
// or the line's first vertex and its distance if none is that far back.
@(private, require_results)
vertex_behind :: proc(
	line: []mln_style.Geometry_Coordinate,
	point: [2]f32,
	segment: int,
	distance: f32,
) -> (
	vertex: int,
	behind: f32,
) {
	next := point
	// `segment` is one of `line`'s vertices, or the slice fails its bounds
	// check.
	#reverse for coordinate, i in line[:segment + 1] {
		at := ([2]f32)(coordinate)
		behind += linalg.distance(at, next)
		next = at
		if behind >= distance {
			return i, behind
		}
	}
	return 0, behind
}

// The stretch of `line` from `before` back to `after` ahead of `distance`
// along it, cut short by the line's ends, with each point mapped by `map_`,
// which gets `data`, and rounded, and an anchor at `distance` with `angle` on
// it.
//
// `around` is memory from `allocator`; free it with `delete`.
@(private, require_results)
line_around :: proc(
	line: []mln_style.Geometry_Coordinate,
	distance: f32,
	before, after: f32,
	angle: f32,
	map_: proc(point: [2]f32, data: $D) -> [2]f32,
	data: D,
	allocator := context.allocator,
) -> (
	around: [dynamic]mln_style.Geometry_Coordinate,
	anchor: Anchor,
) {
	push :: proc(around: ^[dynamic]mln_style.Geometry_Coordinate, point: [2]f32) {
		mapped := glam.vec2_round(point)
		coordinate := [2]i16{support.saturating_cast(i16, mapped.x), support.saturating_cast(i16, mapped.y)}
		if len(around) == 0 || around[len(around) - 1] != coordinate {
			append(around, coordinate)
		}
	}
	// The point of the segment from `a` to `b` at `d` along the line.
	at :: proc(a, b: [2]f32, segment_start, segment_length, d: f32) -> [2]f32 {
		return a + (b - a) * ((d - segment_start) / segment_length) if segment_length > 0.0 else a
	}

	from, to := distance - before, distance + after
	around = make([dynamic]mln_style.Geometry_Coordinate, allocator)
	found := false
	point: [2]f32
	segment: int
	segment_start := f32(0.0)
	it := segments(line)
	for a, b in segments_next(&it) {
		segment_length := linalg.distance(a, b)
		segment_end := segment_start + segment_length
		if segment_end >= from && segment_start <= to {
			push(&around, map_(at(a, b, segment_start, segment_length, support.max_num(from, segment_start)), data))
			if !found && distance < segment_end {
				found = true
				point = glam.vec2_round(map_(at(a, b, segment_start, segment_length, distance), data))
				segment = len(around) - 1
			}
			push(&around, map_(at(a, b, segment_start, segment_length, support.min_num(to, segment_end)), data))
		}
		segment_start = segment_end
	}
	if !found {
		end := ([2]f32)(line[len(line) - 1]) if len(line) > 0 else [2]f32{}
		point = glam.vec2_round(map_(end, data))
		segment = max(len(around) - 2, 0)
	}
	return around, {point = point, angle = angle, segment = segment}
}

// The point `distance` along `line` from its start; `ok` is false past its end.
@(private, require_results)
point_along :: proc(line: []mln_style.Geometry_Coordinate, distance: f32) -> (point: [2]f32, ok: bool) {
	segment_start := f32(0.0)
	it := segments(line)
	for a, b in segments_next(&it) {
		segment_length := linalg.distance(a, b)
		segment_end := segment_start + segment_length
		if distance < segment_end {
			return a + (b - a) * ((distance - segment_start) / segment_length), true
		}
		segment_start = segment_end
	}
	return {}, false
}
