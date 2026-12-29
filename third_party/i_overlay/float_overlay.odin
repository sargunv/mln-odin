package mln_third_party_i_overlay

import i_float "mln:third_party/i_float"
import i_shape "mln:third_party/i_shape"

// Float polygons: a single contour, a list of contours (as slices or as
// i_shape's `Contour` arrays), or a list of shapes. Every form is read as its
// sequence of closed paths; a nil slice has none.
Shape_Resource :: union #no_nil {
	[][2]f64,
	[][][2]f64,
	[]i_shape.Contour,
	[]i_shape.Shape,
}

// Iterates a `Shape_Resource`'s paths in order. The zero value with `resource`
// set starts at the first path.
@(private)
Shape_Resource_Paths :: struct {
	resource: Shape_Resource,
	shape:    int,
	contour:  int,
}

// The next path; `ok` is false past the last one.
@(private)
shape_resource_paths_next :: proc(it: ^Shape_Resource_Paths) -> (path: [][2]f64, ok: bool) {
	switch r in it.resource {
	case [][2]f64:
		if it.contour > 0 {
			return
		}
		it.contour = 1
		return r, true
	case [][][2]f64:
		if it.contour >= len(r) {
			return
		}
		path = r[it.contour]
		it.contour += 1
		return path, true
	case []i_shape.Contour:
		if it.contour >= len(r) {
			return
		}
		path = r[it.contour][:]
		it.contour += 1
		return path, true
	case []i_shape.Shape:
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

// Options of a `Float_Overlay`. The zero value has the defaults.
Overlay_Options :: struct {
	// Preserve collinear points in the input before Boolean operations.
	preserve_input_collinear:  bool,
	// Desired direction for output contours (default outer: CCW / hole: CW).
	output_direction:          Contour_Direction,
	// Preserve collinear points in the output after Boolean operations.
	preserve_output_collinear: bool,
	// Minimum area threshold to include a contour in the result.
	min_output_area:           f64,
	// Meant for OGC-valid shapes. Not supported: it changes nothing.
	ogc:                       bool,
	// Meant for a result without duplicate or nearly identical points. Not
	// supported: it changes nothing.
	clean_result:              bool,
}

OVERLAY_OPTIONS_DEFAULT :: Overlay_Options {
	output_direction = .Counter_Clockwise,
}

// The integer options of `self` on `adapter`'s grid.
@(private)
overlay_options_int_with_adapter :: proc(
	self: ^Overlay_Options,
	adapter: ^i_float.Float_Point_Adapter,
) -> Int_Overlay_Options {
	return {
		preserve_input_collinear = self.preserve_input_collinear,
		output_direction = self.output_direction,
		preserve_output_collinear = self.preserve_output_collinear,
		min_output_area = u64(i_float.float_point_adapter_round_sqr_len_to_int(adapter, self.min_output_area)),
		ogc = self.ogc,
	}
}

// A boolean operation on polygons of floating-point coordinates: add the
// polygons, then ask for the result of a rule with `float_overlay`.
//
// Its arrays come from the allocator it is made with; free with
// `float_overlay_destroy`.
Float_Overlay :: struct {
	overlay:      Overlay, // Owned.
	clean_result: bool,
	adapter:      i_float.Float_Point_Adapter,
}

// Makes an empty overlay with the default options and solver.
//
// - `adapter`: Converts coordinates to the integer grid and back.
// - `capacity`: How many segments to make room for, best the number of edges.
//
// Allocates from `allocator`; free with `float_overlay_destroy`.
float_overlay_with_adapter :: proc(
	adapter: i_float.Float_Point_Adapter,
	capacity: int,
	allocator := context.allocator,
) -> Float_Overlay {
	return float_overlay_make_custom(adapter, OVERLAY_OPTIONS_DEFAULT, solver_auto, capacity, allocator)
}

// Makes an empty overlay.
//
// - `adapter`: Converts coordinates to the integer grid and back.
// - `capacity`: How many segments to make room for, best the number of edges.
//
// Allocates from `allocator`; free with `float_overlay_destroy`.
float_overlay_make_custom :: proc(
	adapter: i_float.Float_Point_Adapter,
	options: Overlay_Options,
	solver: Solver,
	capacity: int,
	allocator := context.allocator,
) -> Float_Overlay {
	adapter, options := adapter, options
	return {
		overlay = overlay_make_custom(
			capacity,
			overlay_options_int_with_adapter(&options, &adapter),
			solver,
			allocator,
		),
		clean_result = options.clean_result,
		adapter = adapter,
	}
}

// Makes an overlay of the subject `subj` and the clip `clip`, on the grid that
// fits them best. Their paths are closed by themselves: the last point need not
// repeat the first.
//
//	subj := [][2]f64{{0, 0}, {0, 5}, {5, 5}, {5, 0}}
//	clip := [][2]f64{{2, 2}, {2, 4}, {4, 4}, {4, 2}}
//
//	overlay := float_overlay_from_subj_and_clip(subj, clip)
//	defer float_overlay_destroy(&overlay)
//	result := float_overlay(&overlay, .Difference, .Even_Odd)
//	defer i_shape.shapes_destroy(&result)
//	assert(len(result) == 1)
//
// A coordinate that is not finite, or whose magnitude is past
// `i_float.F64_MAX_COORDINATE`, gives an overlay without paths, whose every
// result is empty.
//
// Allocates from `allocator`; free with `float_overlay_destroy`.
float_overlay_from_subj_and_clip :: proc(subj, clip: Shape_Resource, allocator := context.allocator) -> Float_Overlay {
	adapter, ok := float_overlay_adapter_with_paths_conservative(subj, clip)
	if !ok {
		return float_overlay_with_adapter(adapter, 0, allocator)
	}
	capacity := shape_resource_point_count(subj) + shape_resource_point_count(clip)
	overlay := float_overlay_with_adapter(adapter, capacity, allocator)
	float_overlay_unsafe_add_source(&overlay, subj, .Subject)
	float_overlay_unsafe_add_source(&overlay, clip, .Clip)
	return overlay
}

// `i_float.float_point_adapter_with_iter_conservative` over the points of
// `subj`'s paths, then `clip`'s. Not `ok` for invalid coordinates, with the
// zero adapter, which converts no point.
@(private = "file")
float_overlay_adapter_with_paths_conservative :: proc(
	subj, clip: Shape_Resource,
) -> (
	adapter: i_float.Float_Point_Adapter,
	ok: bool,
) {
	rect: i_float.Float_Rect
	has_point := false
	for resource in ([2]Shape_Resource{subj, clip}) {
		paths := Shape_Resource_Paths {
			resource = resource,
		}
		for path in shape_resource_paths_next(&paths) {
			for p in path {
				if !has_point {
					first, err := i_float.float_rect_with_point(p)
					if err != .None {
						return {}, false
					}
					rect = first
					has_point = true
				} else if i_float.float_rect_add_point(&rect, p) != .None {
					return {}, false
				}
			}
		}
	}
	return i_float.float_point_adapter_make_conservative(rect), true
}

@(private = "file")
shape_resource_point_count :: proc(resource: Shape_Resource) -> int {
	count := 0
	paths := Shape_Resource_Paths {
		resource = resource,
	}
	for path in shape_resource_paths_next(&paths) {
		count += len(path)
	}
	return count
}

// Adds the paths of `resource` to the subject or the clip. They must lie inside
// the adapter's bounds.
float_overlay_unsafe_add_source :: proc(self: ^Float_Overlay, resource: Shape_Resource, shape_type: Shape_Type) {
	paths := Shape_Resource_Paths {
		resource = resource,
	}
	points := make([dynamic]i_float.Int_Point, self.overlay.allocator)
	defer delete(points)
	for contour in shape_resource_paths_next(&paths) {
		clear(&points)
		for p in contour {
			append(&points, i_float.float_point_adapter_float_to_int(&self.adapter, p))
		}
		overlay_add_path_iter(&self.overlay, points[:], shape_type)
	}
}

float_overlay_destroy :: proc(self: ^Float_Overlay) {
	overlay_destroy(&self.overlay)
	self^ = {}
}

// Combines the subject and the clip by `overlay_rule`, each filled by
// `fill_rule`. The first contour of a shape is its outer boundary, the rest are
// holes in it; the options' `output_direction` says which way they run. Shapes
// below the options' minimum area are left out.
//
// Returns memory from `allocator`; free with `i_shape.shapes_destroy`.
float_overlay :: proc(
	self: ^Float_Overlay,
	overlay_rule: Overlay_Rule,
	fill_rule: Fill_Rule,
	allocator := context.allocator,
) -> i_shape.Shapes {
	shapes := overlay_overlay(&self.overlay, overlay_rule, fill_rule, self.overlay.allocator)
	defer i_shape.int_shapes_destroy(&shapes)
	return i_shape.int_shapes_to_float(shapes[:], &self.adapter, allocator)
}

// `float_overlay_from_subj_and_clip`. Allocates from `allocator`; free with
// `float_overlay_destroy`.
float_overlay_with_subj_and_clip :: proc(subj, clip: Shape_Resource, allocator := context.allocator) -> Float_Overlay {
	return float_overlay_from_subj_and_clip(subj, clip, allocator)
}
