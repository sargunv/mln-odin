package mln_third_party_i_overlay

import "base:runtime"

import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// Integer polygons: a single contour, a list of contours, or a list of shapes.
// Every form is read as its sequence of closed paths; a nil slice has none.
Int_Shape_Resource :: union #no_nil {
	[]i_float.Int_Point,
	[]i_shape.Int_Contour,
	[]i_shape.Int_Shape,
}

// Iterates an `Int_Shape_Resource`'s paths in order. The zero value with
// `resource` set starts at the first path.
@(private)
Int_Shape_Resource_Paths :: struct {
	resource: Int_Shape_Resource,
	shape:    int,
	contour:  int,
}

// The next path; `ok` is false past the last one.
@(private)
int_shape_resource_paths_next :: proc(it: ^Int_Shape_Resource_Paths) -> (path: []i_float.Int_Point, ok: bool) {
	switch r in it.resource {
	case []i_float.Int_Point:
		if it.contour > 0 {
			return
		}
		it.contour = 1
		return r, true
	case []i_shape.Int_Contour:
		if it.contour >= len(r) {
			return
		}
		path = r[it.contour][:]
		it.contour += 1
		return path, true
	case []i_shape.Int_Shape:
		for it.shape < len(r) {
			shape := r[it.shape]
			if it.contour < len(shape) {
				path = shape[it.contour][:]
				it.contour += 1
				return path, true
			}
			it.shape += 1
			it.contour = 0
		}
	}
	return
}

// Clips open paths ("strings") of integer points by polygons: add both, then
// ask for the clipped paths with `string_overlay_clip_string_lines`.
//
// Coordinates must be within `-2^30 ..= 2^30 - 1`, which is not checked.
//
// Its arrays come from `allocator`; free with `string_overlay_destroy`
// (`string_overlay_clip_string_lines` consumes it).
String_Overlay :: struct {
	options:       Int_Overlay_Options,
	sort_buffer:   Sort_Buffer(Shape_Count_String), // Owned.
	segments:      [dynamic]Segment(Shape_Count_String), // Owned.
	split_solver:  Split_Solver, // Owned.
	graph_builder: Graph_Builder(Shape_Count_String, [dynamic]int), // Owned.
	allocator:     runtime.Allocator,
}

// Makes an empty overlay with room for `capacity` edges. Allocates from
// `allocator`; free with `string_overlay_destroy`.
string_overlay_with_options :: proc(
	capacity: int,
	options: Int_Overlay_Options,
	allocator := context.allocator,
) -> String_Overlay {
	return {
		options = options,
		sort_buffer = sort_buffer_make(Shape_Count_String, allocator),
		segments = make([dynamic]Segment(Shape_Count_String), 0, capacity, allocator),
		split_solver = split_solver_make(allocator),
		graph_builder = graph_builder_make(Shape_Count_String, [dynamic]int, string_graph_node_destroy, allocator),
		allocator = allocator,
	}
}

string_overlay_destroy :: proc(self: ^String_Overlay) {
	sort_buffer_destroy(&self.sort_buffer)
	delete(self.segments)
	split_solver_destroy(&self.split_solver)
	graph_builder_destroy(&self.graph_builder)
	self^ = {}
}

// Makes an overlay with the closed paths of `shape` as its polygons. Allocates
// from `allocator`; free with `string_overlay_destroy`.
string_overlay_from_shape :: proc(shape: Int_Shape_Resource, allocator := context.allocator) -> String_Overlay {
	return string_overlay_from_shape_custom(shape, {}, allocator)
}

// `string_overlay_from_shape` with options. Allocates from `allocator`; free
// with `string_overlay_destroy`.
string_overlay_from_shape_custom :: proc(
	shape: Int_Shape_Resource,
	options: Int_Overlay_Options,
	allocator := context.allocator,
) -> String_Overlay {
	capacity := 0
	paths := Int_Shape_Resource_Paths {
		resource = shape,
	}
	for path in int_shape_resource_paths_next(&paths) {
		capacity += len(path)
	}
	overlay := string_overlay_with_options(capacity, options, allocator)
	string_overlay_add_shape_source(&overlay, shape)
	return overlay
}

// Adds resource paths as closed polygon contours.
string_overlay_add_shape_source :: proc(self: ^String_Overlay, resource: Int_Shape_Resource) {
	paths := Int_Shape_Resource_Paths {
		resource = resource,
	}
	for contour in int_shape_resource_paths_next(&paths) {
		string_overlay_add_shape_contour(self, contour)
	}
}

// Adds the closed path `iter` to the clipping polygons.
string_overlay_add_shape_contour_iter :: proc(self: ^String_Overlay, iter: []i_float.Int_Point) {
	dynamic_append_path_iter(&self.segments, iter, .Subject, false)
}

// Adds the closed path `contour` to the clipping polygons.
string_overlay_add_shape_contour :: proc(self: ^String_Overlay, contour: []i_float.Int_Point) {
	string_overlay_add_shape_contour_iter(self, contour)
}

// Adds a line to clip.
string_overlay_add_string_line :: proc(self: ^String_Overlay, line: Int_Line) {
	if line[0] != line[1] {
		segment := segment_with_ab(
			line[0],
			line[1],
			direct = Shape_Count_String{clip = STRING_BACK_CLIP},
			invert = Shape_Count_String{clip = STRING_FORWARD_CLIP},
		)
		append(&self.segments, segment)
	}
}

// Adds an open path to clip.
string_overlay_add_string_path :: proc(self: ^String_Overlay, path: []i_float.Int_Point) {
	if len(path) < 2 {
		return
	}
	a := path[0]
	for b in path[1:] {
		string_overlay_add_string_line(self, {a, b})
		a = b
	}
}

// Clips the added lines and paths by the polygons, filled by `fill_rule`.
//
// Consumes (destroys) the overlay. Returns the clipped sections of the
// input lines in memory from `allocator`; free each path, then the array.
string_overlay_clip_string_lines :: proc(
	self: String_Overlay,
	fill_rule: Fill_Rule,
	clip_rule: Clip_Rule,
	allocator := context.allocator,
) -> i_shape.Int_Paths {
	return string_overlay_clip_string_lines_with_solver(self, fill_rule, clip_rule, solver_auto, allocator)
}

// `string_overlay_clip_string_lines` with a solver of the caller's choice.
//
// Consumes (destroys) the overlay. Returns the clipped sections of the
// input lines in memory from `allocator`; free each path, then the array.
string_overlay_clip_string_lines_with_solver :: proc(
	self: String_Overlay,
	fill_rule: Fill_Rule,
	clip_rule: Clip_Rule,
	solver: Solver,
	allocator := context.allocator,
) -> i_shape.Int_Paths {
	self, solver := self, solver
	defer string_overlay_destroy(&self)
	split_solver_split_segments_with_store(&self.split_solver, &self.segments, &solver, &self.sort_buffer)
	if len(self.segments) == 0 {
		return make(i_shape.Int_Paths, allocator)
	}
	graph := graph_builder_build_string_clip(
		&self.graph_builder,
		fill_rule,
		clip_rule,
		&solver,
		self.segments[:],
		&self.sort_buffer.ends,
	)
	return string_graph_into_clip_string_lines(graph, allocator)
}
