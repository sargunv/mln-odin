// Package i_shape has the contours and shapes that polygon algorithms take and
// return, of integer points and of floating-point ones: their cleanup from
// collinear and duplicate vertices, their area, and the conversion from integer to
// floating point.
//
// Every container is a tree of dynamic arrays from one allocator, which each
// array records; the `_destroy` procs free a whole tree.
//
// It follows the i_shape crate 5.0.0 (MIT).
package mln_third_party_i_shape

Path :: [dynamic][2]f64
// A closed path.
Contour :: [dynamic][2]f64
// The first contour is the outer boundary, the rest are holes.
Shape :: [dynamic]Contour
Shapes :: [dynamic]Shape

// Frees the shape and its contours.
shape_destroy :: proc(self: ^Shape) {
	for &contour in self {
		delete(contour)
	}
	delete(self^)
	self^ = nil
}

// Frees the shapes and everything they own.
shapes_destroy :: proc(self: ^Shapes) {
	for &shape in self {
		shape_destroy(&shape)
	}
	delete(self^)
	self^ = nil
}
