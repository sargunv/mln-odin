package mln_third_party_i_overlay

import "base:runtime"

import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// Configuration options for polygon Boolean operations using `Overlay`.
//
// These options control precision, simplification, and contour filtering
// during the Boolean operation process. You can use this to adjust output
// direction, eliminate small artifacts, or retain collinear points.
Int_Overlay_Options :: struct {
	// Preserve collinear points in the input before Boolean operations.
	preserve_input_collinear:  bool,
	// Desired direction for output contours (default outer: CCW / hole: CW).
	output_direction:          Contour_Direction,
	// Preserve collinear points in the output after Boolean operations.
	preserve_output_collinear: bool,
	// Minimum area threshold to include a contour in the result.
	min_output_area:           u64,
	// Meant for OGC-valid shapes. Not supported: it changes nothing.
	ogc:                       bool,
}

// Which operand of an overlay a path belongs to. `Intersect`, `Union` and `Xor`
// give the same result with the two exchanged.
Shape_Type :: enum u8 {
	Subject,
	Clip,
}

// Represents the winding direction of a contour.
Contour_Direction :: enum u8 {
	Counter_Clockwise,
	Clockwise,
}

// A boolean operation on polygons of integer points: add their paths, then ask
// for the result of a rule with `overlay_overlay`.
//
// Coordinates must be within `-2^30 ..= 2^30 - 1`, which is not checked.
//
// Its arrays come from `allocator`; free with `overlay_destroy`.
Overlay :: struct {
	solver:         Solver,
	options:        Int_Overlay_Options,
	boolean_buffer: Maybe(Boolean_Extraction_Buffer), // Owned.
	sort_buffer:    Sort_Buffer(Shape_Count_Boolean), // Owned.
	segments:       [dynamic]Segment(Shape_Count_Boolean), // Owned.
	split_solver:   Split_Solver, // Owned.
	graph_builder:  Graph_Builder(Shape_Count_Boolean, Overlay_Node), // Owned.
	allocator:      runtime.Allocator,
}

// Makes an empty overlay with the default options and solver, and room for
// `capacity` edges. Allocates from `allocator`; free with `overlay_destroy`.
overlay_make :: proc(capacity: int, allocator := context.allocator) -> Overlay {
	return overlay_make_custom(capacity, {}, solver_auto, allocator)
}

// Makes an empty overlay with room for `capacity` edges. Allocates from
// `allocator`; free with `overlay_destroy`.
overlay_make_custom :: proc(
	capacity: int,
	options: Int_Overlay_Options,
	solver: Solver,
	allocator := context.allocator,
) -> Overlay {
	return {
		solver = solver,
		options = options,
		boolean_buffer = boolean_extraction_buffer_default(allocator),
		sort_buffer = sort_buffer_make(Shape_Count_Boolean, allocator),
		segments = make([dynamic]Segment(Shape_Count_Boolean), 0, capacity, allocator),
		split_solver = split_solver_make(allocator),
		graph_builder = graph_builder_make(Shape_Count_Boolean, Overlay_Node, overlay_node_destroy, allocator),
		allocator = allocator,
	}
}

overlay_destroy :: proc(self: ^Overlay) {
	if buffer, ok := &self.boolean_buffer.?; ok {
		boolean_extraction_buffer_destroy(buffer)
	}
	sort_buffer_destroy(&self.sort_buffer)
	delete(self.segments)
	split_solver_destroy(&self.split_solver)
	graph_builder_destroy(&self.graph_builder)
	self^ = {}
}

// Adds the closed path `iter` to the subject or the clip.
overlay_add_path_iter :: proc(self: ^Overlay, iter: []i_float.Int_Point, shape_type: Shape_Type) {
	dynamic_append_path_iter(&self.segments, iter, shape_type, self.options.preserve_input_collinear)
}

// Combines the subject and the clip by `overlay_rule`, each filled by
// `fill_rule`. The first contour of a shape is its outer boundary, the rest are
// holes in it; the options' `output_direction` says which way they run. Contours
// below the options' minimum area are left out.
//
//	left_rect := []i_float.Int_Point{{0, 0}, {0, 10}, {10, 10}, {10, 0}}
//	right_rect := []i_float.Int_Point{{10, 0}, {10, 10}, {20, 10}, {20, 0}}
//	overlay := overlay_make(8)
//	defer overlay_destroy(&overlay)
//	overlay_add_path_iter(&overlay, left_rect, .Subject)
//	overlay_add_path_iter(&overlay, right_rect, .Clip)
//
//	result := overlay_overlay(&overlay, .Union, .Even_Odd)
//	defer i_shape.int_shapes_destroy(&result)
//
// The overlay keeps its (split) segments and may run again. Returns memory
// from `allocator`; free with `i_shape.int_shapes_destroy`.
overlay_overlay :: proc(
	self: ^Overlay,
	overlay_rule: Overlay_Rule,
	fill_rule: Fill_Rule,
	allocator := context.allocator,
) -> i_shape.Int_Shapes {
	split_solver_split_segments_with_store(&self.split_solver, &self.segments, &self.solver, &self.sort_buffer)
	if len(self.segments) == 0 {
		return make(i_shape.Int_Shapes, allocator)
	}
	if self.boolean_buffer == nil {
		self.boolean_buffer = boolean_extraction_buffer_default(self.allocator)
	}
	graph := graph_builder_build_boolean_overlay(
		&self.graph_builder,
		fill_rule,
		overlay_rule,
		self.options,
		&self.solver,
		self.segments[:],
		&self.sort_buffer.ends,
	)
	buffer, _ := &self.boolean_buffer.?
	return overlay_graph_extract_shapes(&graph, overlay_rule, buffer, allocator)
}
