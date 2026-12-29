package mln_third_party_i_shape

import "core:slice"

import i_float "mln:third_party/i_float"

// A closed path of integer points.
Int_Contour :: [dynamic]i_float.Int_Point
// The first contour is the outer boundary, the rest are holes.
Int_Shape :: [dynamic]Int_Contour
Int_Shapes :: [dynamic]Int_Shape

// Frees the shape and its contours.
int_shape_destroy :: proc(self: ^Int_Shape) {
	for &contour in self {
		delete(contour)
	}
	delete(self^)
	self^ = nil
}

// Frees the shapes and everything they own.
int_shapes_destroy :: proc(self: ^Int_Shapes) {
	for &shape in self {
		int_shape_destroy(&shape)
	}
	delete(self^)
	self^ = nil
}

// A deep copy. Returns memory from `allocator`; free it with
// `int_shape_destroy`.
@(private)
int_shape_clone :: proc(self: []Int_Contour, allocator := context.allocator) -> Int_Shape {
	shape := make(Int_Shape, 0, len(self), allocator)
	for contour in self {
		append(&shape, slice.clone_to_dynamic(contour[:], allocator))
	}
	return shape
}
