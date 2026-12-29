package mln_third_party_i_shape

import i_float "mln:third_party/i_float"

// Converts each point with `adapter`. Returns memory from `allocator`; free it
// with `delete`.
int_path_to_float :: proc(
	self: []i_float.Int_Point,
	adapter: ^i_float.Float_Point_Adapter,
	allocator := context.allocator,
) -> Path {
	path := make(Path, 0, len(self), allocator)
	for p in self {
		append(&path, i_float.float_point_adapter_int_to_float(adapter, p))
	}
	return path
}

// Converts each contour with `adapter`. Returns memory from `allocator`; free
// it with `shape_destroy`.
int_shape_to_float :: proc(
	self: []Int_Contour,
	adapter: ^i_float.Float_Point_Adapter,
	allocator := context.allocator,
) -> Shape {
	shape := make(Shape, 0, len(self), allocator)
	for path in self {
		append(&shape, int_path_to_float(path[:], adapter, allocator))
	}
	return shape
}

// Converts each shape with `adapter`. Returns memory from `allocator`; free it
// with `shapes_destroy`.
int_shapes_to_float :: proc(
	self: []Int_Shape,
	adapter: ^i_float.Float_Point_Adapter,
	allocator := context.allocator,
) -> Shapes {
	shapes := make(Shapes, 0, len(self), allocator)
	for shape in self {
		append(&shapes, int_shape_to_float(shape[:], adapter, allocator))
	}
	return shapes
}
