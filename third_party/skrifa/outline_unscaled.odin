package mln_third_party_skrifa

// Compact representation of an unscaled, unhinted outline.

import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// The largest coordinate magnitude, in font units, that the autohinter
// takes.
//
// Its analysis subtracts points and scales the differences in `i32`, which
// overflows near `1 << 27`. Only a transformed component far outside the em
// reaches this bound.
@(private = "file")
MAX_COORD :: i32(1 << 24)

// Clamps a coordinate in font units to the range the autohinter takes.
@(private)
clamp_coord :: proc(value: i32) -> i32 {
	return clamp(value, -MAX_COORD, MAX_COORD)
}

// A point of an outline in font units, with a contour start flag.
@(private)
Unscaled_Point :: struct {
	x:                i32,
	y:                i32,
	flags:            read_fonts.Point_Flags,
	is_contour_start: bool,
}

@(private)
unscaled_point_is_on_curve :: proc(self: Unscaled_Point) -> bool {
	return .On_Curve in self.flags
}

// A buffer that collects the points of an outline.
//
// It is an `Unscaled_Outline_Sink`: draw into `&buf.unscaled_outline_sink`.
//
// Make one with `unscaled_outline_buf_make`; destroy it with
// `unscaled_outline_buf_destroy`.
@(private)
Unscaled_Outline_Buf :: struct {
	unscaled_outline_sink: read_fonts.Unscaled_Outline_Sink,
	points:                [dynamic]Unscaled_Point, // Owned.
	// True after a contour starts and before its first point is added.
	starting:              bool,
}

// Returns an empty buffer, which allocates from `allocator`; free with
// `unscaled_outline_buf_destroy`.
@(private)
unscaled_outline_buf_make :: proc(allocator := context.allocator) -> Unscaled_Outline_Buf {
	return {
		unscaled_outline_sink = {vtable = &unscaled_outline_buf_vtable},
		points = make([dynamic]Unscaled_Point, allocator),
	}
}

// Frees the points.
@(private)
unscaled_outline_buf_destroy :: proc(self: ^Unscaled_Outline_Buf) {
	delete(self.points)
	self^ = {}
}

@(private)
unscaled_outline_buf_clear :: proc(self: ^Unscaled_Outline_Buf) {
	clear(&self.points)
	self.starting = false
}

// The points collected so far. Borrowed: valid until `self` changes.
@(private)
unscaled_outline_buf_as_ref :: proc(self: ^Unscaled_Outline_Buf) -> Unscaled_Outline_Ref {
	return {points = self.points[:]}
}

@(private = "file", rodata)
unscaled_outline_buf_vtable := read_fonts.Unscaled_Outline_Sink_VTable {
	start_contour = unscaled_outline_buf_start_contour,
	point         = unscaled_outline_buf_point,
	end_contour   = unscaled_outline_buf_end_contour,
}

@(private = "file")
unscaled_outline_buf_start_contour :: proc(sink: ^read_fonts.Unscaled_Outline_Sink) {
	self := container_of(sink, Unscaled_Outline_Buf, "unscaled_outline_sink")
	self.starting = true
}

@(private = "file")
unscaled_outline_buf_point :: proc(sink: ^read_fonts.Unscaled_Outline_Sink, x, y: i32, flags: read_fonts.Point_Flags) {
	self := container_of(sink, Unscaled_Outline_Buf, "unscaled_outline_sink")
	append(
		&self.points,
		Unscaled_Point{x = clamp_coord(x), y = clamp_coord(y), flags = flags, is_contour_start = self.starting},
	)
	self.starting = false
}

@(private = "file")
unscaled_outline_buf_end_contour :: proc(sink: ^read_fonts.Unscaled_Outline_Sink) {
	self := container_of(sink, Unscaled_Outline_Buf, "unscaled_outline_sink")
	self.starting = false
}

@(private)
Unscaled_Outline_Ref :: struct {
	points: []Unscaled_Point, // Borrowed: valid until the outline's buffer changes.
}

// Returns the range of contour points and the index of the point within
// that contour for the last point where `f` returns true.
//
// This is common code used for finding extrema when materializing blue
// zones.
//
// For example: <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/autofit/aflatin.c#L509>
@(private)
unscaled_outline_ref_find_last_contour :: proc(
	self: Unscaled_Outline_Ref,
	f: proc(point: ^Unscaled_Point, data: $D) -> bool,
	data: D,
) -> (
	contour: support.Range(int),
	point: int,
	ok: bool,
) {
	if len(self.points) == 0 {
		return {}, 0, false
	}
	best_contour: support.Range(int)
	// Index of the best point relative to the start of the best contour
	best_point := 0
	cur_contour: support.Range(int)
	found_best_in_cur_contour := false
	for &cur_point, point_ix in self.points {
		if cur_point.is_contour_start {
			if found_best_in_cur_contour {
				best_contour = cur_contour
			}
			cur_contour = {point_ix, point_ix}
			found_best_in_cur_contour = false
			// Ignore single point contours
			if point_ix + 1 >= len(self.points) || self.points[point_ix + 1].is_contour_start {
				continue
			}
		}
		cur_contour.end += 1
		if f(&cur_point, data) {
			best_point = point_ix - cur_contour.start
			found_best_in_cur_contour = true
		}
	}
	if found_best_in_cur_contour {
		best_contour = cur_contour
	}
	if best_contour.start < best_contour.end {
		return best_contour, best_point, true
	}
	return {}, 0, false
}
