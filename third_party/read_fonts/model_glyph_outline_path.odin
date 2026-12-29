package mln_third_party_read_fonts

// Path commands for outlines and sinks that receive them.

import "mln:support"
import font_types "mln:third_party/font_types"

// Receives the path commands for an outline.
//
// To receive the outline's points in font units, use `Unscaled_Outline_Sink`.
//
// An interface: an implementation embeds a `Path_Sink` and finds itself from it
// with `container_of`; callers borrow `^Path_Sink`.
Path_Sink :: struct {
	vtable: ^Path_Sink_VTable,
}

Path_Sink_VTable :: struct {
	// Emit a command to begin a new subpath at (x, y).
	move_to:  proc(sink: ^Path_Sink, x, y: f32),
	// Emit a line segment from the current point to (x, y).
	line_to:  proc(sink: ^Path_Sink, x, y: f32),
	// Emit a quadratic bezier segment from the current point with a control
	// point at (cx0, cy0) and ending at (x, y).
	quad_to:  proc(sink: ^Path_Sink, cx0, cy0, x, y: f32),
	// Emit a cubic bezier segment from the current point with control
	// points at (cx0, cy0) and (cx1, cy1) and ending at (x, y).
	curve_to: proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32),
	// Emit a command to close the current subpath.
	close:    proc(sink: ^Path_Sink),
}

// Emit a command to begin a new subpath at (x, y).
path_sink_move_to :: #force_inline proc(sink: ^Path_Sink, x, y: f32) {
	sink.vtable.move_to(sink, x, y)
}

// Emit a line segment from the current point to (x, y).
path_sink_line_to :: #force_inline proc(sink: ^Path_Sink, x, y: f32) {
	sink.vtable.line_to(sink, x, y)
}

// Emit a quadratic bezier segment from the current point with a control
// point at (cx0, cy0) and ending at (x, y).
path_sink_quad_to :: #force_inline proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
	sink.vtable.quad_to(sink, cx0, cy0, x, y)
}

// Emit a cubic bezier segment from the current point with control
// points at (cx0, cy0) and (cx1, cy1) and ending at (x, y).
path_sink_curve_to :: #force_inline proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
	sink.vtable.curve_to(sink, cx0, cy0, cx1, cy1, x, y)
}

// Emit a command to close the current subpath.
path_sink_close :: #force_inline proc(sink: ^Path_Sink) {
	sink.vtable.close(sink)
}

// Single element of a path.
Path_Element :: union #no_nil {
	// Begin a new subpath at (x, y).
	Path_Element_Move_To,
	// Draw a line from the current point to (x, y).
	Path_Element_Line_To,
	// Draw a quadratic bezier from the current point with a control point at
	// (cx0, cy0) and ending at (x, y).
	Path_Element_Quad_To,
	// Draw a cubic bezier from the current point with control points at
	// (cx0, cy0) and (cx1, cy1) and ending at (x, y).
	Path_Element_Curve_To,
	// Close the current subpath.
	Path_Element_Close,
}
Path_Element_Move_To :: struct {
	x: f32,
	y: f32,
}
Path_Element_Line_To :: struct {
	x: f32,
	y: f32,
}
Path_Element_Quad_To :: struct {
	cx0: f32,
	cy0: f32,
	x:   f32,
	y:   f32,
}
Path_Element_Curve_To :: struct {
	cx0: f32,
	cy0: f32,
	cx1: f32,
	cy1: f32,
	x:   f32,
	y:   f32,
}
Path_Element_Close :: struct {}

// A sink that appends each command to `elements`.
Dynamic_Path_Sink :: struct {
	path_sink: Path_Sink,
	elements:  ^[dynamic]Path_Element, // Borrowed: valid while the sink is used.
}

dynamic_path_sink_make :: proc(elements: ^[dynamic]Path_Element) -> Dynamic_Path_Sink {
	return {path_sink = {vtable = &dynamic_path_sink_vtable}, elements = elements}
}

@(private = "file", rodata)
dynamic_path_sink_vtable := Path_Sink_VTable {
	move_to  = dynamic_move_to,
	line_to  = dynamic_line_to,
	quad_to  = dynamic_quad_to,
	curve_to = dynamic_curve_to,
	close    = dynamic_close,
}

@(private = "file")
dynamic_move_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Dynamic_Path_Sink, "path_sink")
	append(self.elements, Path_Element_Move_To{x, y})
}

@(private = "file")
dynamic_line_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Dynamic_Path_Sink, "path_sink")
	append(self.elements, Path_Element_Line_To{x, y})
}

@(private = "file")
dynamic_quad_to :: proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
	self := container_of(sink, Dynamic_Path_Sink, "path_sink")
	append(self.elements, Path_Element_Quad_To{cx0, cy0, x, y})
}

@(private = "file")
dynamic_curve_to :: proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
	self := container_of(sink, Dynamic_Path_Sink, "path_sink")
	append(self.elements, Path_Element_Curve_To{cx0 = cx0, cy0 = cy0, cx1 = cx1, cy1 = cy1, x = x, y = y})
}

@(private = "file")
dynamic_close :: proc(sink: ^Path_Sink) {
	self := container_of(sink, Dynamic_Path_Sink, "path_sink")
	append(self.elements, Path_Element_Close{})
}

// A sink that discards all drawing commands.
Path_Null_Sink :: struct {
	path_sink: Path_Sink,
}

path_null_sink_make :: proc() -> Path_Null_Sink {
	return {path_sink = {vtable = &path_null_sink_vtable}}
}

@(private = "file", rodata)
path_null_sink_vtable := Path_Sink_VTable {
	move_to = proc(sink: ^Path_Sink, _x, _y: f32) {},
	line_to = proc(sink: ^Path_Sink, _x, _y: f32) {},
	quad_to = proc(sink: ^Path_Sink, _cx0, _cy0, _x, _y: f32) {},
	curve_to = proc(sink: ^Path_Sink, _cx0, _cy0, _cx1, _cy1, _x, _y: f32) {},
	close = proc(sink: ^Path_Sink) {},
}

// A sink that collects the control bounds of a glyph outline.
Path_Control_Bounds_Sink :: struct {
	path_sink: Path_Sink,
	bounds:    Maybe(font_types.Bounding_Box(f32)),
}

// Creates an empty sink.
path_control_bounds_sink_make :: proc() -> Path_Control_Bounds_Sink {
	return {path_sink = {vtable = &path_control_bounds_sink_vtable}}
}

@(private = "file")
path_control_bounds_sink_update_bounds :: proc(self: ^Path_Control_Bounds_Sink, x, y: f32) {
	if bb, ok := &self.bounds.?; ok {
		bb.x_min = support.min_num(bb.x_min, x)
		bb.y_min = support.min_num(bb.y_min, y)
		bb.x_max = support.max_num(bb.x_max, x)
		bb.y_max = support.max_num(bb.y_max, y)
	} else {
		self.bounds = font_types.Bounding_Box(f32) {
			x_min = x,
			y_min = y,
			x_max = x,
			y_max = y,
		}
	}
}

@(private = "file", rodata)
path_control_bounds_sink_vtable := Path_Sink_VTable {
	move_to  = path_control_bounds_sink_move_to,
	line_to  = path_control_bounds_sink_line_to,
	quad_to  = path_control_bounds_sink_quad_to,
	curve_to = path_control_bounds_sink_curve_to,
	close    = path_control_bounds_sink_close,
}

@(private = "file")
path_control_bounds_sink_move_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Path_Control_Bounds_Sink, "path_sink")
	path_control_bounds_sink_update_bounds(self, x, y)
}

@(private = "file")
path_control_bounds_sink_line_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Path_Control_Bounds_Sink, "path_sink")
	path_control_bounds_sink_update_bounds(self, x, y)
}

@(private = "file")
path_control_bounds_sink_quad_to :: proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
	self := container_of(sink, Path_Control_Bounds_Sink, "path_sink")
	path_control_bounds_sink_update_bounds(self, cx0, cy0)
	path_control_bounds_sink_update_bounds(self, x, y)
}

@(private = "file")
path_control_bounds_sink_curve_to :: proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
	self := container_of(sink, Path_Control_Bounds_Sink, "path_sink")
	path_control_bounds_sink_update_bounds(self, cx0, cy0)
	path_control_bounds_sink_update_bounds(self, cx1, cy1)
	path_control_bounds_sink_update_bounds(self, x, y)
}

@(private = "file")
path_control_bounds_sink_close :: proc(sink: ^Path_Sink) {}

// A sink that applies an affine transform to every point and forwards the
// result to another sink.
Path_Transform_Sink :: struct {
	path_sink: Path_Sink,
	sink:      ^Path_Sink, // Borrowed: valid while this sink is used.
	transform: font_types.Matrix(f32),
}

// Creates a sink that applies `transform` to each point and forwards
// it to `sink`.
path_transform_sink_make :: proc(sink: ^Path_Sink, transform: font_types.Matrix(f32)) -> Path_Transform_Sink {
	return {path_sink = {vtable = &path_transform_sink_vtable}, sink = sink, transform = transform}
}

@(private = "file", rodata)
path_transform_sink_vtable := Path_Sink_VTable {
	move_to  = path_transform_sink_move_to,
	line_to  = path_transform_sink_line_to,
	quad_to  = path_transform_sink_quad_to,
	curve_to = path_transform_sink_curve_to,
	close    = path_transform_sink_close,
}

@(private = "file")
path_transform_sink_move_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Path_Transform_Sink, "path_sink")
	tx, ty := font_types.matrix_transform(&self.transform, x, y)
	path_sink_move_to(self.sink, tx, ty)
}

@(private = "file")
path_transform_sink_line_to :: proc(sink: ^Path_Sink, x, y: f32) {
	self := container_of(sink, Path_Transform_Sink, "path_sink")
	tx, ty := font_types.matrix_transform(&self.transform, x, y)
	path_sink_line_to(self.sink, tx, ty)
}

@(private = "file")
path_transform_sink_quad_to :: proc(sink: ^Path_Sink, cx0, cy0, x, y: f32) {
	self := container_of(sink, Path_Transform_Sink, "path_sink")
	tcx0, tcy0 := font_types.matrix_transform(&self.transform, cx0, cy0)
	tx, ty := font_types.matrix_transform(&self.transform, x, y)
	path_sink_quad_to(self.sink, tcx0, tcy0, tx, ty)
}

@(private = "file")
path_transform_sink_curve_to :: proc(sink: ^Path_Sink, cx0, cy0, cx1, cy1, x, y: f32) {
	self := container_of(sink, Path_Transform_Sink, "path_sink")
	tcx0, tcy0 := font_types.matrix_transform(&self.transform, cx0, cy0)
	tcx1, tcy1 := font_types.matrix_transform(&self.transform, cx1, cy1)
	tx, ty := font_types.matrix_transform(&self.transform, x, y)
	path_sink_curve_to(self.sink, tcx0, tcy0, tcx1, tcy1, tx, ty)
}

@(private = "file")
path_transform_sink_close :: proc(sink: ^Path_Sink) {
	self := container_of(sink, Path_Transform_Sink, "path_sink")
	path_sink_close(self.sink)
}
