package mln_third_party_read_fonts

// Outlines in font units, as points rather than path commands.
//
// An autohinter needs outline points in the form the `glyf` table stores
// them: whole font units, marked on-curve or off-curve, and grouped by
// contour. `Unscaled_Outline_Sink` receives these points. A `glyf` outline
// provides its points directly. A charstring or a `VARC` composite is drawn
// as a path and converted to points.

import "mln:support"

// Receives the points of an outline in font units, one contour at a time.
//
// An interface: an implementation embeds an `Unscaled_Outline_Sink` and finds
// itself from it with `container_of`; callers borrow `^Unscaled_Outline_Sink`.
Unscaled_Outline_Sink :: struct {
	vtable: ^Unscaled_Outline_Sink_VTable,
}

Unscaled_Outline_Sink_VTable :: struct {
	// Begins a contour.
	start_contour: proc(sink: ^Unscaled_Outline_Sink),
	// Adds a point to the open contour.
	//
	// `flags` indicate whether the point is on the curve or is an off-curve
	// control point of a quadratic or cubic curve. The interpreter marker
	// flags are always clear.
	point:         proc(sink: ^Unscaled_Outline_Sink, x, y: i32, flags: Point_Flags),
	// Ends the open contour.
	end_contour:   proc(sink: ^Unscaled_Outline_Sink),
}

// Begins a contour.
unscaled_outline_sink_start_contour :: #force_inline proc(sink: ^Unscaled_Outline_Sink) {
	sink.vtable.start_contour(sink)
}

// Adds a point to the open contour.
//
// `flags` indicate whether the point is on the curve or is an off-curve
// control point of a quadratic or cubic curve. The interpreter marker
// flags are always clear.
unscaled_outline_sink_point :: #force_inline proc(sink: ^Unscaled_Outline_Sink, x, y: i32, flags: Point_Flags) {
	sink.vtable.point(sink, x, y, flags)
}

// Ends the open contour.
unscaled_outline_sink_end_contour :: #force_inline proc(sink: ^Unscaled_Outline_Sink) {
	sink.vtable.end_contour(sink)
}

// A segment held until the next command. The arrays of two, four and six
// coordinates are a line, a quadratic and a cubic curve; nil is none.
@(private = "file")
Unscaled_Pending_Element :: union {
	[2]f32,
	[4]f32,
	[6]f32,
}

// A `Path_Sink` that converts a path into points and sends them to an
// `Unscaled_Outline_Sink`.
//
// This is used for sources that can only draw a path. The path must be in
// font units. Each segment's end point is held until the next command. When
// a contour closes at its start point, that point is not repeated. This
// matches how FreeType builds a TrueType outline from a charstring.
@(private)
Points_From_Path :: struct {
	path_sink:  Path_Sink,
	sink:       ^Unscaled_Outline_Sink, // Borrowed: valid while this sink is used.
	// True while a contour is open.
	open:       bool,
	last_start: Maybe([2]f32),
	pending:    Unscaled_Pending_Element,
}

@(private)
points_from_path_make :: proc(sink: ^Unscaled_Outline_Sink) -> Points_From_Path {
	return {path_sink = {vtable = &points_from_path_vtable}, sink = sink}
}

@(private = "file")
points_from_path_push :: proc(self: ^Points_From_Path, x, y: f32, flags: Point_Flags) {
	if !self.open {
		unscaled_outline_sink_start_contour(self.sink)
		self.open = true
	}
	// Truncation toward zero, as a charstring coordinate has always been
	// taken into TrueType points here.
	unscaled_outline_sink_point(self.sink, support.saturating_cast(i32, x), support.saturating_cast(i32, y), flags)
}

@(private = "file")
points_from_path_flush_pending :: proc(self: ^Points_From_Path, for_close: bool) {
	pending := self.pending
	self.pending = nil
	end: [2]f32
	switch element in pending {
	case nil:
		return
	case [2]f32:
		end = element
	case [4]f32:
		points_from_path_push(self, element[0], element[1], {})
		end = {element[2], element[3]}
	case [6]f32:
		points_from_path_push(self, element[0], element[1], {.Off_Curve_Cubic})
		points_from_path_push(self, element[2], element[3], {.Off_Curve_Cubic})
		end = {element[4], element[5]}
	}
	last_start, has_start := self.last_start.?
	at_start := has_start && last_start.x == end.x && last_start.y == end.y
	if !for_close || !at_start {
		points_from_path_push(self, end.x, end.y, {.On_Curve})
	}
}

// Ends the open contour, if any.
@(private)
points_from_path_close_contour :: proc(self: ^Points_From_Path) {
	points_from_path_flush_pending(self, true)
	if self.open {
		unscaled_outline_sink_end_contour(self.sink)
		self.open = false
	}
}

@(private = "file", rodata)
points_from_path_vtable := Path_Sink_VTable {
	move_to  = points_from_path_move_to,
	line_to  = points_from_path_line_to,
	quad_to  = points_from_path_quad_to,
	curve_to = points_from_path_curve_to,
	close    = points_from_path_close,
}

@(private = "file")
points_from_path_move_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Points_From_Path, "path_sink")
	points_from_path_close_contour(self)
	points_from_path_push(self, x, y, {.On_Curve})
	self.last_start = [2]f32{x, y}
}

@(private = "file")
points_from_path_line_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Points_From_Path, "path_sink")
	points_from_path_flush_pending(self, false)
	self.pending = [2]f32{x, y}
}

@(private = "file")
points_from_path_quad_to :: proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
	self := container_of(sink, Points_From_Path, "path_sink")
	points_from_path_flush_pending(self, false)
	self.pending = [4]f32{cx0, cy0, x, y}
}

@(private = "file")
points_from_path_curve_to :: proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
	self := container_of(sink, Points_From_Path, "path_sink")
	points_from_path_flush_pending(self, false)
	self.pending = [6]f32{cx0, cy0, cx1, cy1, x, y}
}

@(private = "file")
points_from_path_close :: proc(sink: ^Path_Sink) {
	self := container_of(sink, Points_From_Path, "path_sink")
	points_from_path_close_contour(self)
}
